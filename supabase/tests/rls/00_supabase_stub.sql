-- ============================================================================
-- Ambiente di prova che imita Supabase, quanto basta per le migrazioni e per
-- i test RLS. NON va eseguito in produzione: crea ruoli e funzioni di prova.
--
-- In Supabase esistono già i ruoli anon, authenticated e service_role, lo
-- schema auth con auth.users, auth.uid() e auth.jwt(). Qui li creiamo uguali
-- nel comportamento: auth.uid() legge il claim "sub" dal GUC che i test
-- impostano, come fa PostgREST.
-- ============================================================================

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role nologin bypassrls; end if;
end $$;

create schema if not exists auth;
create schema if not exists extensions;
grant usage on schema public, extensions, auth to anon, authenticated, service_role;

create table if not exists auth.users (
  id                  uuid primary key,
  email               text,
  raw_user_meta_data  jsonb not null default '{}'::jsonb,
  is_anonymous        boolean not null default false,
  encrypted_password  text,
  email_confirmed_at  timestamptz,
  banned_until        timestamptz
);
create table if not exists auth.sessions (
  id      uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  refresh text
);

create or replace function auth.jwt() returns jsonb
language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb;
$$;

create or replace function auth.uid() returns uuid
language sql stable as $$
  select nullif(auth.jwt() ->> 'sub', '')::uuid;
$$;

-- Privilegi di default come in Supabase: le tabelle di public sono accessibili
-- ai ruoli client, e le RLS (più le colonne) fanno il resto.
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
