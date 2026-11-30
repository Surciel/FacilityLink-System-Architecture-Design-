-- Phase 1, step 1 of 3: new data core (tables, ledger triggers, RLS)
--
-- Adds the new schema next to the old tables. Nothing old is changed or
-- dropped, so the current app keeps working until the Phase 2 UI switches
-- over (cutover). Requires the Phase 0 migrations (public.is_admin()).
--
-- The rule this schema enforces: stock changes ONLY by appending a row to
-- stock_movements. items.on_hand is a running total kept by a trigger, it
-- can never go below 0, and ledger rows can never be edited or deleted.
--
-- Naming: the old `requests` table still exists, so the new request header
-- table is `supply_requests` (the assessment's ER diagram calls it
-- `requests`). `units` is reused as it is.

-- Private helpers live outside the API-exposed `public` schema.
create schema if not exists app_private;
revoke all on schema app_private from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- facilities
-- ---------------------------------------------------------------------
create table public.facilities (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique check (btrim(code) <> ''),
  name        text not null check (btrim(name) <> ''),
  is_active   boolean not null default true,
  created_at  timestamptz not null default now()
);
comment on table public.facilities is 'Sections that hold stock. Item codes used to encode this (JMS..., GYM-S-...).';

insert into public.facilities (code, name) values
  ('JMS',   'JMS'),
  ('GYM-S', 'Gymnasium Management Section');

-- ---------------------------------------------------------------------
-- settings (key/value; the Settings page comes in Phase 2)
-- ---------------------------------------------------------------------
create table public.settings (
  key         text primary key,
  value       jsonb not null,
  updated_at  timestamptz not null default now(),
  updated_by  uuid
);
insert into public.settings (key, value) values
  ('allow_over_issue',      'false'::jsonb),  -- D5 / quantity rules: off by default
  ('max_requests_per_hour', '5'::jsonb);      -- per student number / contact number

-- ---------------------------------------------------------------------
-- items (replaces inventory; FKs use the uuid, so item_code is editable)
-- ---------------------------------------------------------------------
create table public.items (
  id               uuid primary key default gen_random_uuid(),
  item_code        text not null unique check (btrim(item_code) <> ''),
  description      text not null,
  facility_id      uuid references public.facilities(id),   -- null = not assigned yet
  unit_id          uuid references public.units(pkid),
  item_type        text not null default 'consumable'
                   check (item_type in ('consumable', 'borrowable')),
  unit_cost        numeric check (unit_cost >= 0),
  on_hand          integer not null default 0 check (on_hand >= 0),
  critical_stock   integer check (critical_stock >= 0),
  stock_threshold  integer check (stock_threshold >= 0),
  is_active        boolean not null default true,
  archived_at      timestamptz,
  archived_by      uuid,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create index items_facility_id_idx on public.items (facility_id);
create index items_unit_id_idx on public.items (unit_id);
comment on column public.items.on_hand is 'Running total of stock_movements. Maintained by trigger only.';
comment on column public.items.is_active is 'false = archived. Items are never deleted (C5).';

-- ---------------------------------------------------------------------
-- supply_requests + request_items
-- ---------------------------------------------------------------------
create sequence public.supply_request_ref_seq;

create table public.supply_requests (
  id               uuid primary key default gen_random_uuid(),
  ref_no           text not null unique default (
                     'FL-' || to_char(now() at time zone 'Asia/Manila', 'YYYY') || '-'
                     || lpad(nextval('public.supply_request_ref_seq')::text, 6, '0')),
  requester_name   text not null check (btrim(requester_name) <> ''),
  requester_type   text not null check (requester_type in ('student', 'faculty')),
  student_no       text,
  contact_no       text,
  college          text,
  department       text,            -- free text until the office list is confirmed (C15)
  facility_id      uuid references public.facilities(id),
  status           text not null default 'pending'
                   check (status in ('pending', 'issued', 'rejected', 'cancelled')),
  reject_reason    text,
  cancel_reason    text,
  reviewed_by      uuid,
  reviewed_at      timestamptz,
  requested_at     timestamptz not null default now(),
  is_backfill      boolean not null default false,
  backfill_reason  text,
  entered_by       uuid,
  legacy_group_id  uuid unique,     -- old requests.request_group_id (cutover)
  created_at       timestamptz not null default now(),
  constraint supply_requests_reject_reason_chk
    check (status <> 'rejected' or nullif(btrim(reject_reason), '') is not null),
  constraint supply_requests_backfill_reason_chk
    check (not is_backfill or nullif(btrim(backfill_reason), '') is not null)
);
create index supply_requests_status_idx on public.supply_requests (status, requested_at desc);
create index supply_requests_student_no_idx on public.supply_requests (student_no, created_at) where student_no is not null;
create index supply_requests_contact_no_idx on public.supply_requests (contact_no, created_at) where contact_no is not null;

create table public.request_items (
  id                   uuid primary key default gen_random_uuid(),
  request_id           uuid not null references public.supply_requests(id),
  item_id              uuid not null references public.items(id),
  qty_requested        integer not null check (qty_requested > 0),   -- never overwritten
  qty_approved         integer check (qty_approved >= 0),            -- null until reviewed
  qty_reason           text check (qty_reason in ('only_available', 'allowed_limit', 'other')),
  qty_note             text,
  qty_returned         integer not null default 0 check (qty_returned >= 0),  -- borrowables
  qty_lost             integer not null default 0 check (qty_lost >= 0),      -- lost or damaged
  due_back             date,
  loan_closed_at       timestamptz,  -- set only for pre-cutover loans closed by the cutover script
  loan_closed_note     text,
  legacy_request_pkid  uuid unique,  -- old requests.pkid (cutover)
  created_at           timestamptz not null default now(),
  constraint request_items_accounted_chk
    check (qty_returned + qty_lost <= coalesce(qty_approved, 0)),
  constraint request_items_other_note_chk
    check (qty_reason is distinct from 'other' or nullif(btrim(qty_note), '') is not null)
);
create index request_items_request_id_idx on public.request_items (request_id);
create index request_items_item_id_idx on public.request_items (item_id);

-- ---------------------------------------------------------------------
-- stock_movements: the ledger (append-only)
-- ---------------------------------------------------------------------
create table public.stock_movements (
  id               bigint generated always as identity primary key,
  item_id          uuid not null references public.items(id),
  qty_change       integer not null check (qty_change <> 0),
  kind             text not null
                   check (kind in ('OPENING', 'DELIVERY', 'ISSUE', 'RETURN', 'ADJUSTMENT')),
  request_item_id  uuid references public.request_items(id),
  reason           text,
  occurred_at      timestamptz not null default now(),  -- when it happened (reports use this)
  performed_by     uuid,                                -- auth.uid(); null = system/cutover
  created_at       timestamptz not null default now(),  -- when it was recorded
  constraint stock_movements_sign_chk check (
       (kind = 'DELIVERY' and qty_change > 0)
    or (kind = 'ISSUE'    and qty_change < 0)
    or (kind = 'RETURN'   and qty_change > 0)
    or  kind in ('OPENING', 'ADJUSTMENT')),
  constraint stock_movements_request_item_chk check (
    (kind in ('ISSUE', 'RETURN')) = (request_item_id is not null)),
  constraint stock_movements_reason_chk check (
    kind not in ('OPENING', 'ADJUSTMENT') or nullif(btrim(reason), '') is not null)
);
create index stock_movements_item_idx on public.stock_movements (item_id, occurred_at);
create index stock_movements_request_item_idx on public.stock_movements (request_item_id) where request_item_id is not null;
create index stock_movements_occurred_idx on public.stock_movements (occurred_at);
comment on table public.stock_movements is
  'Append-only stock ledger. The only way stock changes. on_hand = sum(qty_change).';

-- ---------------------------------------------------------------------
-- loan_returns: one row per return event (borrowables)
-- ---------------------------------------------------------------------
create table public.loan_returns (
  id               bigint generated always as identity primary key,
  request_item_id  uuid not null references public.request_items(id),
  qty_returned     integer not null default 0 check (qty_returned >= 0),
  qty_lost         integer not null default 0 check (qty_lost >= 0),
  note             text,
  returned_at      timestamptz not null default now(),
  recorded_by      uuid,
  created_at       timestamptz not null default now(),
  check (qty_returned + qty_lost > 0),
  check (qty_lost = 0 or nullif(btrim(note), '') is not null)
);
create index loan_returns_request_item_idx on public.loan_returns (request_item_id);

-- ---------------------------------------------------------------------
-- Ledger triggers
-- ---------------------------------------------------------------------

-- Every ledger row moves items.on_hand. The CHECK (on_hand >= 0) on items
-- makes an insert that would go negative fail, and the whole transaction
-- with it.
create function app_private.apply_stock_movement()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.items
     set on_hand = on_hand + new.qty_change
   where id = new.item_id;
  return new;
end;
$$;

create trigger stock_movements_apply
  after insert on public.stock_movements
  for each row execute function app_private.apply_stock_movement();

-- Ledger rows are permanent. Mistakes are corrected with a new ADJUSTMENT.
create function app_private.reject_ledger_change()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'stock_movements is append-only; record a correcting ADJUSTMENT instead'
    using errcode = '42501';
end;
$$;

create trigger stock_movements_no_update_delete
  before update or delete on public.stock_movements
  for each row execute function app_private.reject_ledger_change();
create trigger stock_movements_no_truncate
  before truncate on public.stock_movements
  for each statement execute function app_private.reject_ledger_change();

-- items.on_hand may only change through the ledger trigger above
-- (trigger depth 2). A direct UPDATE or a non-zero INSERT is refused,
-- whoever runs it. Also keeps updated_at current.
create function app_private.guard_item_on_hand()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if new.on_hand <> 0 then
      raise exception 'new items start at on_hand = 0; record an OPENING or DELIVERY movement'
        using errcode = '42501';
    end if;
  elsif new.on_hand is distinct from old.on_hand and pg_trigger_depth() < 2 then
    raise exception 'on_hand changes only through stock_movements'
      using errcode = '42501';
  end if;
  if tg_op = 'UPDATE' then
    new.updated_at := now();
  end if;
  return new;
end;
$$;

create trigger items_guard_on_hand
  before insert or update on public.items
  for each row execute function app_private.guard_item_on_hand();

revoke all on all functions in schema app_private from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- Views
-- ---------------------------------------------------------------------
-- Borrowables that are out (open until everything is returned or lost).
create view public.open_loans
with (security_invoker = true)
as
select
  ri.id                                            as request_item_id,
  r.id                                             as request_id,
  r.ref_no,
  r.requester_name,
  r.requester_type,
  r.student_no,
  r.contact_no,
  r.department,
  i.id                                             as item_id,
  i.item_code,
  i.description,
  ri.qty_approved                                  as qty_lent,
  ri.qty_returned,
  ri.qty_lost,
  ri.qty_approved - ri.qty_returned - ri.qty_lost  as qty_out,
  r.reviewed_at                                    as issued_at,
  ri.due_back,
  (ri.due_back is not null
   and ri.due_back < (now() at time zone 'Asia/Manila')::date) as is_overdue
from public.request_items ri
join public.supply_requests r on r.id = ri.request_id
join public.items i on i.id = ri.item_id
where i.item_type = 'borrowable'
  and r.status = 'issued'
  and ri.loan_closed_at is null
  and ri.qty_approved > ri.qty_returned + ri.qty_lost;

-- ---------------------------------------------------------------------
-- RLS and privileges
--
-- Supabase's default privileges grant everything on new tables to anon
-- and authenticated, so start from nothing and grant back only what is
-- needed. Stock, requests and loans are written ONLY through the
-- functions in the next migration (SECURITY DEFINER), never directly.
-- ---------------------------------------------------------------------
alter table public.facilities      enable row level security;
alter table public.settings        enable row level security;
alter table public.items           enable row level security;
alter table public.supply_requests enable row level security;
alter table public.request_items   enable row level security;
alter table public.stock_movements enable row level security;
alter table public.loan_returns    enable row level security;

revoke all on public.facilities, public.settings, public.items, public.supply_requests,
              public.request_items, public.stock_movements, public.loan_returns,
              public.open_loans
  from anon, authenticated;
revoke all on sequence public.supply_request_ref_seq from anon, authenticated;

-- facilities: everyone reads; admins edit
grant select on public.facilities to anon, authenticated;
grant insert, update on public.facilities to authenticated;
create policy "Anyone can read facilities" on public.facilities
  for select to anon, authenticated using (true);
create policy "Admins can add facilities" on public.facilities
  for insert to authenticated with check ((select public.is_admin()));
create policy "Admins can edit facilities" on public.facilities
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

-- settings: admins only
grant select, update on public.settings to authenticated;
create policy "Admins can read settings" on public.settings
  for select to authenticated using ((select public.is_admin()));
create policy "Admins can edit settings" on public.settings
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

-- items: the request page reads active items (only the columns it needs);
-- admins read all and edit the descriptive columns. on_hand, is_active and
-- the archive columns are not writable by clients (ledger / archive_item).
grant select (id, item_code, description, facility_id, unit_id, item_type, on_hand, is_active)
  on public.items to anon;
grant select on public.items to authenticated;
grant insert (item_code, description, facility_id, unit_id, item_type, unit_cost,
              critical_stock, stock_threshold)
  on public.items to authenticated;
grant update (item_code, description, facility_id, unit_id, item_type, unit_cost,
              critical_stock, stock_threshold)
  on public.items to authenticated;
create policy "Anyone can read active items" on public.items
  for select to anon, authenticated using (is_active);
create policy "Admins can read all items" on public.items
  for select to authenticated using ((select public.is_admin()));
create policy "Admins can add items" on public.items
  for insert to authenticated with check ((select public.is_admin()));
create policy "Admins can edit items" on public.items
  for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));

-- requests, request items, ledger, returns: admins read; nobody writes directly
grant select on public.supply_requests, public.request_items, public.stock_movements,
                public.loan_returns, public.open_loans
  to authenticated;
create policy "Admins can read supply_requests" on public.supply_requests
  for select to authenticated using ((select public.is_admin()));
create policy "Admins can read request_items" on public.request_items
  for select to authenticated using ((select public.is_admin()));
create policy "Admins can read stock_movements" on public.stock_movements
  for select to authenticated using ((select public.is_admin()));
create policy "Admins can read loan_returns" on public.loan_returns
  for select to authenticated using ((select public.is_admin()));
