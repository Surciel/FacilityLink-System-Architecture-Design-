-- Minimal stand-in for the parts of Supabase that Phase 0 touches, so the
-- migrations can be tested on a plain local Postgres:
--   roles anon / authenticated / service_role, auth.users, auth.uid(),
--   Supabase's default grants, and a tiny pg_cron (cron.job + unschedule).
-- auth.uid() reads request.jwt.claims the same way Supabase's does.

create role anon nologin noinherit;
create role authenticated nologin noinherit;
create role service_role nologin noinherit bypassrls;

create schema auth;
create table auth.users (id uuid primary key, email text);
create function auth.uid() returns uuid language sql stable as $$
  select nullif(
    coalesce(
      current_setting('request.jwt.claim.sub', true),
      (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')
    ), '')::uuid
$$;
grant usage on schema auth to anon, authenticated, service_role;

grant usage on schema public to anon, authenticated, service_role;
alter default privileges in schema public grant all on tables    to anon, authenticated, service_role;
alter default privileges in schema public grant all on functions to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;

create schema cron;
create table cron.job (
  jobid bigserial primary key, jobname text, schedule text, command text, active boolean default true
);
create function cron.unschedule(job_id bigint) returns boolean language sql as $$
  delete from cron.job where jobid = job_id returning true
$$;
create function cron.schedule(job_name text, sched text, cmd text) returns bigint language sql as $$
  insert into cron.job (jobname, schedule, command) values (job_name, sched, cmd) returning jobid
$$;
