-- Run BEFORE the Phase 0 migrations. Shows the holes are real on the
-- baseline schema. Everything is rolled back.
\set ON_ERROR_STOP 1
begin;

-- S1 + S4: with only the anon key, insert an already-approved request and
-- use the SECURITY DEFINER RPC to add 1000 units of stock to JMS010.
set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
insert into public.requests (pkid, item_no, quantity_requested, status, created_at)
values ('00000000-0000-0000-0000-00000000a001', 'JMS010', 1001, 'approved', now());
select * from public.adjust_request_quantity('00000000-0000-0000-0000-00000000a001', 1);
reset role;
do $$ begin
  if (select remaining_stock from public.inventory where item_no = 'JMS010') <> 1080 then
    raise exception 'expected the S1 exploit to work on the baseline';
  end if;
  raise notice 'BASELINE S1: anon moved JMS010 stock 80 -> 1080 (hole confirmed)';
end $$;

-- S3: anon can read profiles, including access_key
set local role anon;
do $$ begin
  if (select count(*) from public.profiles) <> 1 then raise exception 'expected anon to read profiles'; end if;
  raise notice 'BASELINE S3: anon can read profiles (hole confirmed)';
end $$;
reset role;

-- B1: insufficient stock still deducts and returns two rows
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"1b887311-7bf8-4d95-b493-06f08715bf68","role":"authenticated"}', true);
-- JMS003 has 0 in stock; its approved request is for 5. Ask for 9 (delta 4).
do $$
declare n int; s int;
begin
  select count(*) into n from public.adjust_request_quantity('bd3090c0-843a-4872-b626-a3dc6dcc7370', 9);
  select remaining_stock into s from public.inventory where item_no = 'JMS003';
  if n <> 2 or s <> -4 then raise exception 'expected B1 bug: rows=%, stock=%', n, s; end if;
  raise notice 'BASELINE B1: insufficient stock returned % rows and stock went to % (bug confirmed)', n, s;
end $$;
reset role;

-- S2: a signed-in user with no admin profile can update stock
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000b0');
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000b0","role":"authenticated"}', true);
do $$
declare n int;
begin
  update public.inventory set remaining_stock = 999 where item_no = 'JMS134';
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'expected non-admin update to work on baseline'; end if;
  raise notice 'BASELINE S2: non-admin account updated inventory (hole confirmed)';
end $$;
reset role;

rollback;
