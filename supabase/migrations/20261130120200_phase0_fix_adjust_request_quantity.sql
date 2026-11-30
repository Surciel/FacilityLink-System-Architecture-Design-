-- Phase 0, step 3 of 4: lock down and fix adjust_request_quantity
--
-- Fixes (see mark_down_texts/SCHEMA_BASELINE_2026-11-30.md):
--   S1  The function is SECURITY DEFINER (bypasses RLS) and anon could call
--       it, so anyone with the public key could move any item's stock.
--       Now only admins can call it: EXECUTE is revoked from PUBLIC and
--       anon, and the body checks public.is_admin().
--   B1  `RETURN QUERY` doesn't exit a plpgsql function, so on "insufficient
--       stock" it still deducted and returned two rows (false, then true).
--       The Inbox read the first row, saw false, and applied the change a
--       second time. Every error path now ends with RETURN.
--   Advisor: search_path is pinned and every table name is qualified.
--
-- The signature and return shape (success boolean, message text) are
-- unchanged, so InboxPage.tsx keeps working. Phase 1 replaces this
-- function with approve_and_issue.

create or replace function public.adjust_request_quantity(p_pkid uuid, p_new_qty integer)
returns table(success boolean, message text)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  r     public.requests%rowtype;
  inv   public.inventory%rowtype;
  delta integer;
begin
  if not public.is_admin() then
    raise exception 'not authorized' using errcode = '42501';
  end if;

  if p_new_qty is null or p_new_qty <= 0 then
    return query select false, 'quantity must be greater than 0'::text;
    return;
  end if;

  -- Lock the request row
  select * into r from public.requests where pkid = p_pkid for update;
  if not found then
    return query select false, 'request not found'::text;
    return;
  end if;

  delta := p_new_qty - coalesce(r.quantity_requested, 0);

  -- Stock only moves for approved requests (stock leaves at approval)
  if r.status = 'approved' and delta <> 0 then
    select * into inv from public.inventory where item_no = r.item_no for update;
    if not found then
      return query select false, 'inventory not found'::text;
      return;
    end if;

    if delta > 0 and coalesce(inv.remaining_stock, 0) < delta then
      return query select false, 'insufficient stock'::text;
      return;
    end if;

    update public.inventory
       set remaining_stock = coalesce(remaining_stock, 0) - delta
     where item_no = inv.item_no;
  end if;

  update public.requests set quantity_requested = p_new_qty where pkid = p_pkid;

  return query select true, 'ok'::text;
end;
$function$;

revoke all on function public.adjust_request_quantity(uuid, integer) from public, anon, authenticated;
grant execute on function public.adjust_request_quantity(uuid, integer) to authenticated, service_role;
