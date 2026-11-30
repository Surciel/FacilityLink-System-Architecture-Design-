-- Phase 0, step 4 of 4: stop the broken monthly snapshot job
--
-- capture_monthly_snapshot() (B2) writes NULL week/total/balance columns,
-- and on its schedule (00:00 UTC on the 1st) it labels rows with the NEW
-- month. inventory_history is still empty after two runs. Its next run is
-- 2026-12-01 00:00 UTC (08:00 Manila).
--
-- This unschedules the job and stops the public key from calling the
-- function. The function itself is kept (unchanged body) until Phase 3's
-- close_month replaces it. To turn the job back on:
--   select cron.schedule('monthly-inventory-snapshot', '0 0 1 * *',
--                        'SELECT capture_monthly_snapshot()');

do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'cron') then
    perform cron.unschedule(j.jobid)
      from cron.job j
     where j.jobname = 'monthly-inventory-snapshot';
  end if;
end
$$;

-- Pin search_path (advisor). The body uses unqualified table names in
-- public, so pin it to public rather than ''.
alter function public.capture_monthly_snapshot() set search_path = public;

revoke all on function public.capture_monthly_snapshot() from public, anon, authenticated;
grant execute on function public.capture_monthly_snapshot() to service_role;
