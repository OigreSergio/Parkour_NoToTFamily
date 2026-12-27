-- ============================================================================
-- Test RLS e dei tetti di contenuto. Ogni test impersona un ruolo (anon,
-- authenticated) con il suo claim "sub", come farebbe PostgREST, e verifica
-- sia il caso permesso sia quello negato.
--
-- Se un test fallisce, la transazione si interrompe e lo script esce con
-- errore: la CI diventa rossa.
-- ============================================================================
\set ON_ERROR_STOP on
begin;

-- Utilità di prova ---------------------------------------------------------
create or replace function pg_temp.as_user(uid uuid) returns void
language plpgsql as $$
begin
  if uid is null then
    perform set_config('request.jwt.claims', '{}', false);
    set role anon;
  else
    perform set_config('request.jwt.claims',
      json_build_object('sub', uid, 'role', 'authenticated')::text, false);
    set role authenticated;
  end if;
end $$;

create or replace function pg_temp.as_admin_db() returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '{}', false);
  reset role;
end $$;

create or replace function pg_temp.check(cond boolean, msg text) returns void
language plpgsql as $$
begin
  if not coalesce(cond, false) then
    raise exception 'FALLITO: %', msg;
  end if;
end $$;

-- true se l'istruzione viene negata per privilegi insufficienti
create or replace function pg_temp.denied(stmt text) returns boolean
language plpgsql as $$
begin
  execute stmt;
  return false;
exception when insufficient_privilege then
  return true;
end $$;

-- Fixture (come postgres, RLS bypassate) ------------------------------------
-- Gli account nascono dal trigger handle_new_user, come in produzione.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-00000000a001', 'minore@example.test'),
  ('00000000-0000-0000-0000-00000000a002', 'adulto@example.test'),
  ('00000000-0000-0000-0000-00000000a003', 'senza-onboarding@example.test'),
  ('00000000-0000-0000-0000-00000000a004', 'admin@example.test');

update public.member_profiles set birth_date = '2012-06-01', experience_band = 'over_10_years'
  where user_id = '00000000-0000-0000-0000-00000000a001';
update public.member_profiles set birth_date = '1990-03-15', experience_band = 'few_months'
  where user_id = '00000000-0000-0000-0000-00000000a002';
-- a003: nessuna data di nascita (onboarding non completato)
update public.profiles set role = 'admin' where id = '00000000-0000-0000-0000-00000000a004';

insert into public.videos (title, url, category, level, difficulty) values
  ('base',         'https://example.test/b', 'practice', 'beginner',     2),
  ('intermedio',   'https://example.test/i', 'practice', 'intermediate', 5),
  ('avanzato',     'https://example.test/a', 'practice', 'advanced',     9);

-- 1. Visitatore anonimo: niente contenuti oltre il livello base -------------
do $$
declare n int;
begin
  perform pg_temp.as_user(null);
  select count(*) into n from public.videos where level = 'advanced';
  perform pg_temp.check(n = 0, 'anonimo vede video avanzati (F3)');
  select count(*) into n from public.videos where level = 'intermediate';
  perform pg_temp.check(n = 0, 'anonimo vede video intermedi (F3)');
  perform pg_temp.as_admin_db();
end $$;

-- 2. Utente senza onboarding: nessun contenuto oltre il default (F2) --------
do $$
declare n int;
begin
  perform pg_temp.as_user('00000000-0000-0000-0000-00000000a003');
  select count(*) into n from public.videos where level = 'advanced';
  perform pg_temp.check(n = 0, 'utente senza data di nascita vede video avanzati (F2)');
  select count(*) into n from public.videos;
  perform pg_temp.check(n = 1, 'utente senza onboarding dovrebbe vedere solo il livello base');
  perform pg_temp.as_admin_db();
end $$;

-- 3. Minorenne (14 anni) con 10 anni di pratica dichiarati: tetto dell'età --
do $$
declare n int;
begin
  perform pg_temp.as_user('00000000-0000-0000-0000-00000000a001');
  select count(*) into n from public.videos where level = 'advanced';
  perform pg_temp.check(n = 0, 'minorenne vede video avanzati');
  select count(*) into n from public.videos where difficulty > 4;
  perform pg_temp.check(n = 0, 'minorenne vede difficoltà oltre il tetto dell età');
  perform pg_temp.as_admin_db();
end $$;

-- 4. Adulto che dichiara pochi mesi di pratica: tetto dell'esperienza -------
do $$
declare n int;
begin
  perform pg_temp.as_user('00000000-0000-0000-0000-00000000a002');
  select count(*) into n from public.videos where level <> 'beginner';
  perform pg_temp.check(n = 0, 'adulto con pochi mesi vede livelli superiori al base');
  perform pg_temp.as_admin_db();
end $$;

-- 5. Admin vede tutto -----------------------------------------------------
do $$
declare n int;
begin
  perform pg_temp.as_user('00000000-0000-0000-0000-00000000a004');
  select count(*) into n from public.videos;
  perform pg_temp.check(n = 3, 'admin non vede tutto il catalogo');
  perform pg_temp.as_admin_db();
end $$;

-- 6. Profili: il ruolo e lo stato non sono leggibili da chi non è admin -----
do $$
begin
  perform pg_temp.as_user(null);
  perform pg_temp.check(pg_temp.denied('select role from public.profiles limit 1'),
    'anonimo legge la colonna role dei profili (F4)');
  perform pg_temp.check(not pg_temp.denied('select display_name from public.profiles limit 1'),
    'anonimo non riesce a leggere il nome pubblico');
  perform pg_temp.as_admin_db();

  perform pg_temp.as_user('00000000-0000-0000-0000-00000000a002');
  perform pg_temp.check(pg_temp.denied('select role from public.profiles'),
    'utente legge la colonna role di altri profili (F4)');
  perform pg_temp.as_admin_db();
end $$;

-- 7. Data di nascita: scrivibile ma non leggibile neanche dal proprietario --
do $$
begin
  perform pg_temp.as_user('00000000-0000-0000-0000-00000000a001');
  perform pg_temp.check(pg_temp.denied('select birth_date from public.member_profiles'),
    'il membro rilegge la propria data di nascita');
  perform pg_temp.as_admin_db();
end $$;

-- 8. Un utente non può promuovere se stesso ad admin ----------------------
do $$
begin
  perform pg_temp.as_user('00000000-0000-0000-0000-00000000a002');
  perform pg_temp.check(pg_temp.denied(
    'update public.profiles set role = ''admin'' where id = ''00000000-0000-0000-0000-00000000a002'''),
    'utente può impostare il proprio ruolo a admin');
  perform pg_temp.as_admin_db();
end $$;

-- 9. Ogni tabella di public ha RLS attiva (masterplan 6.7 / S0-6) ----------
do $$
declare n int;
begin
  select count(*) into n from pg_tables
    where schemaname = 'public' and not rowsecurity;
  perform pg_temp.check(n = 0, 'tabelle in public senza RLS attiva: ' || n);
end $$;

rollback;
\echo 'Test RLS: tutti superati'
