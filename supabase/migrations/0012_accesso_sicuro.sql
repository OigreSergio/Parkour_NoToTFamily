-- ============================================================================
-- 0012 — Accesso sicuro: sessioni sul server, avvisi, link monouso, limiti.
--
-- Perché il numero 0012: i numeri 0003-0011 sono usati due volte, su `main` e
-- sul branch `claude/parkour-app-launch-plan-ki06d8`. Questo file non dipende
-- da nessuna delle due serie: richiede solo `auth.users`, `public.profiles`
-- (con `id` e `role`) e `public.spots` (con `id uuid`), che esistono sia nello
-- schema del repository sia in quello reale di produzione.
--
-- Chi lo usa: il gateway in `gateway/`, con la chiave segreta, attraverso le
-- funzioni `gw_*`. Nessuna di queste funzioni è eseguibile da anon o
-- authenticated, e lo schema `pk_private` non è esposto dall'API.
--
-- Cosa NON c'è: nessuna password (le conserva Supabase Auth, come hash
-- bcrypt), nessun token in chiaro (solo SHA-256), nessun indirizzo IP in
-- chiaro (solo HMAC, calcolato dal gateway).
--
-- Si può rieseguire senza danni. Eseguire in una transazione unica.
-- ============================================================================

create schema if not exists pk_private;
revoke all on schema pk_private from public;
-- Serve alle policy RLS per chiamare pk_private.is_admin(): non dà accesso
-- alle tabelle dello schema, su cui nessun privilegio viene concesso.
grant usage on schema pk_private to anon, authenticated, service_role;

-- ----------------------------------------------------------------------------
-- Tabelle private
-- ----------------------------------------------------------------------------
create table if not exists pk_private.sessions (
  id_hash      text primary key,
  user_id      uuid not null references auth.users (id) on delete cascade,
  access_enc   text not null,
  refresh_enc  text not null,
  access_exp   timestamptz not null,
  ip_hash      text not null,
  device_hash  text not null,
  user_agent   text not null default '',
  created_at   timestamptz not null default now(),
  last_seen    timestamptz not null default now(),
  expires_at   timestamptz not null,
  idle_seconds int not null,
  revoked_at   timestamptz
);
create index if not exists sessions_user_idx on pk_private.sessions (user_id);

create table if not exists pk_private.trusted_devices (
  user_id     uuid not null references auth.users (id) on delete cascade,
  device_hash text not null,
  created_at  timestamptz not null default now(),
  primary key (user_id, device_hash)
);

-- Una riga per tentativo, scritta PRIMA di controllare la password: cento
-- richieste in parallelo non possono superare il limite tutte insieme.
create table if not exists pk_private.login_attempts (
  id          bigint generated always as identity primary key,
  email_hash  text not null,
  user_id     uuid references auth.users (id) on delete cascade,
  ip_hash     text not null,
  device_hash text not null,
  at          timestamptz not null default now(),
  cleared_at  timestamptz
);
create index if not exists login_attempts_idx on pk_private.login_attempts (email_hash, at);

create table if not exists pk_private.security_alerts (
  token_hash text primary key,
  user_id    uuid not null references auth.users (id) on delete cascade,
  kind       text not null check (kind in ('failed_logins', 'new_device')),
  since      timestamptz not null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  answer     text check (answer in ('yes', 'no')),
  answered_at timestamptz
);
create index if not exists security_alerts_user_idx on pk_private.security_alerts (user_id, created_at);

-- I dispositivi e gli indirizzi a cui un avviso si riferisce.
create table if not exists pk_private.alert_sources (
  token_hash  text not null references pk_private.security_alerts (token_hash) on delete cascade,
  ip_hash     text not null,
  device_hash text not null,
  primary key (token_hash, ip_hash, device_hash)
);

create table if not exists pk_private.account_blocks (
  user_id    uuid not null references auth.users (id) on delete cascade,
  kind       text not null check (kind in ('ip', 'device')),
  value_hash text not null,
  until      timestamptz not null,
  primary key (user_id, kind, value_hash)
);

create table if not exists pk_private.one_time_tokens (
  token_hash text primary key,
  user_id    uuid not null references auth.users (id) on delete cascade,
  purpose    text not null check (purpose in ('reset', 'confirm')),
  expires_at timestamptz not null,
  used_at    timestamptz
);

create table if not exists pk_private.rate_limits (
  key          text not null,
  window_start timestamptz not null,
  hits         int not null,
  primary key (key, window_start)
);

create table if not exists pk_private.events (
  id      bigint generated always as identity primary key,
  user_id uuid references auth.users (id) on delete cascade,
  kind    text not null,
  detail  text not null default '',
  at      timestamptz not null default now()
);
create index if not exists events_user_idx on pk_private.events (user_id, at desc);

-- RLS attiva anche qui, senza policy: se un domani qualcuno esponesse lo
-- schema, la risposta resterebbe "niente".
do $$
declare t text;
begin
  for t in select tablename from pg_tables where schemaname = 'pk_private' loop
    execute format('alter table pk_private.%I enable row level security', t);
    execute format('revoke all on pk_private.%I from public, anon, authenticated', t);
  end loop;
end $$;

-- ----------------------------------------------------------------------------
-- Ruolo e stato di un profilo, qualunque sia la forma della tabella.
-- `banned` e `username` esistono in produzione ma non nelle migrazioni; il
-- passaggio per jsonb evita di dipendere dalle colonne.
-- ----------------------------------------------------------------------------
create or replace function pk_private.profile_info(p_user uuid)
returns table (role text, banned boolean, name text)
language sql stable security definer set search_path = ''
as $$
  select coalesce(j ->> 'role', 'user'),
         coalesce((j ->> 'banned')::boolean, false),
         coalesce(nullif(j ->> 'username', ''), nullif(j ->> 'display_name', ''), 'atleta')
  from (select to_jsonb(p) as j from public.profiles p where p.id = p_user) s;
$$;
revoke all on function pk_private.profile_info(uuid) from public;

create or replace function pk_private.is_admin()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce((select i.role = 'admin' and not i.banned
                   from pk_private.profile_info(auth.uid()) i), false);
$$;
revoke all on function pk_private.is_admin() from public;
grant execute on function pk_private.is_admin() to anon, authenticated, service_role;

-- ----------------------------------------------------------------------------
-- Rate limit a finestra fissa, atomico. true = consentito.
-- ----------------------------------------------------------------------------
create or replace function public.gw_rate_hit(p_key text, p_max int, p_window int)
returns boolean
language sql security definer set search_path = ''
as $$
  insert into pk_private.rate_limits as r (key, window_start, hits)
  values (p_key, to_timestamp(floor(extract(epoch from now()) / p_window) * p_window), 1)
  on conflict (key, window_start) do update set hits = r.hits + 1
  returning hits <= p_max;
$$;

create or replace function public.gw_event(p_user uuid, p_kind text, p_detail text default '')
returns void
language sql security definer set search_path = ''
as $$
  insert into pk_private.events (user_id, kind, detail)
  values (p_user, p_kind, left(coalesce(p_detail, ''), 300));
$$;

create or replace function public.gw_user_by_email(p_email text)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('id', u.id, 'email', u.email,
                            'confirmed', u.email_confirmed_at is not null)
  from auth.users u where lower(u.email) = lower(p_email) limit 1;
$$;

create or replace function public.gw_user_by_id(p_user uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('id', u.id, 'email', u.email) from auth.users u where u.id = p_user;
$$;

-- ----------------------------------------------------------------------------
-- Accesso: prenota il tentativo e dice se la password si può controllare.
--
--  * dispositivo già usato con successo da questo account: 5 errori suoi;
--  * dispositivo sconosciuto: 5 errori in tutto sull'account. Chi attacca da
--    mille indirizzi diversi non ottiene mille volte 5 tentativi, e il
--    titolare continua a entrare dal suo dispositivo.
-- ----------------------------------------------------------------------------
create or replace function public.gw_login_begin(
  p_email text, p_email_hash text, p_ip text, p_device text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  uid uuid;
  trusted boolean;
  fails int;
  attempt bigint;
begin
  -- Un accesso alla volta per account: senza, due richieste parallele
  -- leggerebbero lo stesso conteggio.
  perform pg_advisory_xact_lock(hashtextextended(p_email_hash, 0));

  select u.id into uid from auth.users u where lower(u.email) = lower(p_email) limit 1;
  trusted := exists (select 1 from pk_private.trusted_devices d
                     where d.user_id = uid and d.device_hash = p_device);

  if exists (select 1 from pk_private.account_blocks b
             where b.user_id = uid and b.until > now()
               and ((b.kind = 'device' and b.value_hash = p_device)
                 or (b.kind = 'ip' and b.value_hash = p_ip and not trusted))) then
    return jsonb_build_object('allowed', false);
  end if;

  select count(*) into fails from pk_private.login_attempts a
  where a.email_hash = p_email_hash and a.cleared_at is null
    and a.at > now() - interval '15 minutes'
    and (not trusted or a.device_hash = p_device);
  if fails >= 5 then
    return jsonb_build_object('allowed', false);
  end if;

  insert into pk_private.login_attempts (email_hash, user_id, ip_hash, device_hash)
  values (p_email_hash, uid, p_ip, p_device) returning id into attempt;
  return jsonb_build_object('allowed', true, 'attempt', attempt);
end $$;

-- Password sbagliata. Al quinto errore crea l'avviso, al massimo uno l'ora.
create or replace function public.gw_login_failed(p_attempt bigint, p_token_hash text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  a pk_private.login_attempts%rowtype;
  fails int;
  first_at timestamptz;
begin
  select * into a from pk_private.login_attempts where id = p_attempt;
  if a.user_id is null then return jsonb_build_object('alert', false); end if;
  perform pg_advisory_xact_lock(hashtextextended(a.email_hash, 0));

  select count(*), min(at) into fails, first_at from pk_private.login_attempts
  where email_hash = a.email_hash and cleared_at is null and at > now() - interval '15 minutes';

  if fails < 5 or exists (
    select 1 from pk_private.security_alerts s
    where s.user_id = a.user_id and s.kind = 'failed_logins'
      and s.created_at > now() - interval '1 hour') then
    return jsonb_build_object('alert', false);
  end if;

  insert into pk_private.security_alerts (token_hash, user_id, kind, since, expires_at)
  values (p_token_hash, a.user_id, 'failed_logins', first_at, now() + interval '24 hours');
  insert into pk_private.alert_sources (token_hash, ip_hash, device_hash)
  select distinct p_token_hash, l.ip_hash, l.device_hash from pk_private.login_attempts l
  where l.email_hash = a.email_hash and l.cleared_at is null and l.at >= first_at;
  perform public.gw_event(a.user_id, 'accesso_fallito_5', '');
  return jsonb_build_object('alert', true, 'user_id', a.user_id);
end $$;

-- Password giusta: crea la sessione. Se il dispositivo è nuovo e l'account ne
-- aveva già altri, prepara un avviso "nuovo dispositivo".
create or replace function public.gw_login_ok(
  p_attempt bigint, p_user uuid, p_id_hash text, p_access text, p_refresh text,
  p_access_exp timestamptz, p_ip text, p_device text, p_ua text, p_alert_hash text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  info record;
  is_new boolean;
  notify boolean;
begin
  select * into info from pk_private.profile_info(p_user);
  if coalesce(info.banned, false) then return jsonb_build_object('ok', false); end if;

  update pk_private.login_attempts set cleared_at = now()
  where id = p_attempt or (user_id = p_user and device_hash = p_device and cleared_at is null);

  is_new := not exists (select 1 from pk_private.trusted_devices
                        where user_id = p_user and device_hash = p_device);
  notify := is_new and exists (select 1 from pk_private.trusted_devices where user_id = p_user);

  insert into pk_private.trusted_devices (user_id, device_hash)
  values (p_user, p_device) on conflict do nothing;

  -- Le sessioni admin durano meno: 12 ore, 1 ora di inattività.
  insert into pk_private.sessions
    (id_hash, user_id, access_enc, refresh_enc, access_exp, ip_hash, device_hash, user_agent,
     expires_at, idle_seconds)
  values (p_id_hash, p_user, p_access, p_refresh, p_access_exp, p_ip, p_device, left(p_ua, 200),
     now() + case when info.role = 'admin' then interval '12 hours' else interval '30 days' end,
     case when info.role = 'admin' then 3600 else 604800 end);

  if notify then
    insert into pk_private.security_alerts (token_hash, user_id, kind, since, expires_at)
    values (p_alert_hash, p_user, 'new_device', now(), now() + interval '24 hours');
    insert into pk_private.alert_sources values (p_alert_hash, p_ip, p_device);
  end if;
  perform public.gw_event(p_user, case when is_new then 'accesso_nuovo_dispositivo' else 'accesso' end, left(p_ua, 200));
  return jsonb_build_object('ok', true, 'notify', notify);
end $$;

-- ----------------------------------------------------------------------------
-- Sessioni
-- ----------------------------------------------------------------------------
create or replace function public.gw_session_get(p_id_hash text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  s pk_private.sessions%rowtype;
  info record;
begin
  update pk_private.sessions set last_seen = now()
  where id_hash = p_id_hash and revoked_at is null and expires_at > now()
    and last_seen > now() - make_interval(secs => idle_seconds)
  returning * into s;
  if s.id_hash is null then return null; end if;

  -- Ruolo e ban si rileggono a ogni richiesta: togliere i permessi a un admin
  -- ha effetto subito, non alla scadenza del suo token.
  select * into info from pk_private.profile_info(s.user_id);
  if coalesce(info.banned, false) then
    update pk_private.sessions set revoked_at = now() where id_hash = p_id_hash;
    return null;
  end if;
  return jsonb_build_object(
    'user_id', s.user_id, 'access_enc', s.access_enc, 'refresh_enc', s.refresh_enc,
    'access_exp', extract(epoch from s.access_exp)::bigint,
    'role', coalesce(info.role, 'user'), 'name', coalesce(info.name, 'atleta'),
    'email', (select u.email from auth.users u where u.id = s.user_id));
end $$;

create or replace function public.gw_session_refresh(
  p_id_hash text, p_access text, p_refresh text, p_access_exp timestamptz)
returns void
language sql security definer set search_path = ''
as $$
  update pk_private.sessions
  set access_enc = p_access, refresh_enc = p_refresh, access_exp = p_access_exp
  where id_hash = p_id_hash and revoked_at is null;
$$;

create or replace function public.gw_session_revoke(p_id_hash text)
returns void
language sql security definer set search_path = ''
as $$
  update pk_private.sessions set revoked_at = now(), access_enc = '', refresh_enc = ''
  where id_hash = p_id_hash and revoked_at is null;
$$;

-- Chiude le sessioni di un utente (tutte, o tutte tranne una), anche quelle di
-- Supabase Auth: un vecchio token di rinnovo salvato in un browser muore qui.
create or replace function public.gw_sessions_revoke_user(p_user uuid, p_except text default null)
returns int
language plpgsql security definer set search_path = ''
as $$
declare n int;
begin
  update pk_private.sessions set revoked_at = now(), access_enc = '', refresh_enc = ''
  where user_id = p_user and revoked_at is null and id_hash is distinct from p_except;
  get diagnostics n = row_count;
  if p_except is null and to_regclass('auth.sessions') is not null then
    begin
      execute 'delete from auth.sessions where user_id = $1' using p_user;
    exception when insufficient_privilege then
      -- Le sessioni del gateway sono comunque chiuse: non si annulla tutto.
      raise warning 'auth.sessions non cancellabile da questo ruolo';
    end;
  end if;
  return n;
end $$;

create or replace function public.gw_my_activity(p_user uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'sessions', coalesce((select jsonb_agg(jsonb_build_object(
        'ua', s.user_agent, 'created_at', s.created_at, 'last_seen', s.last_seen) order by s.last_seen desc)
      from pk_private.sessions s where s.user_id = p_user and s.revoked_at is null and s.expires_at > now()), '[]'),
    'events', coalesce((select jsonb_agg(x) from (
        select e.kind, e.detail, e.at from pk_private.events e
        where e.user_id = p_user order by e.at desc limit 30) x), '[]'));
$$;

-- ----------------------------------------------------------------------------
-- Link monouso (reimpostazione password, conferma email)
-- ----------------------------------------------------------------------------
create or replace function public.gw_token_create(
  p_token_hash text, p_user uuid, p_purpose text, p_ttl int)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  -- Vale solo l'ultimo link chiesto.
  delete from pk_private.one_time_tokens where user_id = p_user and purpose = p_purpose;
  insert into pk_private.one_time_tokens (token_hash, user_id, purpose, expires_at)
  values (p_token_hash, p_user, p_purpose, now() + make_interval(secs => p_ttl));
end $$;

create or replace function public.gw_token_valid(p_token_hash text, p_purpose text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from pk_private.one_time_tokens
    where token_hash = p_token_hash and purpose = p_purpose and used_at is null and expires_at > now());
$$;

-- Lo consuma in un'unica istruzione: due richieste insieme, una sola vince.
create or replace function public.gw_token_claim(p_token_hash text, p_purpose text)
returns uuid
language sql security definer set search_path = ''
as $$
  update pk_private.one_time_tokens set used_at = now()
  where token_hash = p_token_hash and purpose = p_purpose and used_at is null and expires_at > now()
  returning user_id;
$$;

create or replace function public.gw_token_release(p_token_hash text)
returns void
language sql security definer set search_path = ''
as $$
  update pk_private.one_time_tokens set used_at = null where token_hash = p_token_hash;
$$;

-- Password cambiata: fuori tutti, niente più blocchi per questo dispositivo.
create or replace function public.gw_password_changed(p_user uuid, p_device text, p_ip text)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform public.gw_sessions_revoke_user(p_user, null);
  delete from pk_private.trusted_devices where user_id = p_user;
  insert into pk_private.trusted_devices (user_id, device_hash) values (p_user, p_device);
  delete from pk_private.account_blocks
  where user_id = p_user and value_hash in (p_device, p_ip);
  update pk_private.login_attempts set cleared_at = now() where user_id = p_user and cleared_at is null;
  delete from pk_private.one_time_tokens where user_id = p_user and purpose = 'reset';
  perform public.gw_event(p_user, 'password_cambiata', '');
end $$;

-- ----------------------------------------------------------------------------
-- "Stai provando ad accedere?"
-- ----------------------------------------------------------------------------
create or replace function public.gw_alert_get(p_token_hash text)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('kind', kind, 'since', since) from pk_private.security_alerts
  where token_hash = p_token_hash and answer is null and expires_at > now();
$$;

create or replace function public.gw_alert_answer(p_token_hash text, p_answer text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  al pk_private.security_alerts%rowtype;
  closed int := 0;
  compromised boolean := false;
begin
  update pk_private.security_alerts set answer = p_answer, answered_at = now()
  where token_hash = p_token_hash and answer is null and expires_at > now()
  returning * into al;
  if al.token_hash is null then return null; end if;

  if p_answer = 'yes' then
    -- Era il titolare: i tentativi falliti non contano più.
    update pk_private.login_attempts set cleared_at = now()
    where user_id = al.user_id and cleared_at is null;
    perform public.gw_event(al.user_id, 'avviso_ero_io', '');
  else
    -- Non era lui: si chiudono TUTTE le sessioni (chi attacca può aver
    -- indovinato dopo), il dispositivo e l'indirizzo dei tentativi restano
    -- fuori da questo account anche con la password giusta.
    -- Se da quel dispositivo qualcuno è entrato davvero, conosce la password:
    -- il gateway la annulla, e si rientra solo dal link nella casella.
    compromised := al.kind = 'new_device' or exists (
      select 1 from pk_private.sessions x join pk_private.alert_sources s
        on s.token_hash = p_token_hash and s.device_hash = x.device_hash
      where x.user_id = al.user_id and x.created_at >= al.since);
    closed := public.gw_sessions_revoke_user(al.user_id, null);
    delete from pk_private.trusted_devices d using pk_private.alert_sources s
    where s.token_hash = p_token_hash and d.user_id = al.user_id and d.device_hash = s.device_hash;
    insert into pk_private.account_blocks (user_id, kind, value_hash, until)
    select distinct al.user_id, 'device', s.device_hash, now() + interval '365 days'
      from pk_private.alert_sources s where s.token_hash = p_token_hash
    union
    select distinct al.user_id, 'ip', s.ip_hash, now() + interval '24 hours'
      from pk_private.alert_sources s where s.token_hash = p_token_hash
    on conflict (user_id, kind, value_hash) do update set until = excluded.until;
    perform public.gw_event(al.user_id, 'avviso_non_ero_io', closed || ' sessioni chiuse');
  end if;
  return jsonb_build_object('user_id', al.user_id, 'closed', closed, 'compromised', compromised);
end $$;

-- ----------------------------------------------------------------------------
-- Commenti agli spot. Testo semplice: chi lo mostra lo codifica.
-- ----------------------------------------------------------------------------
create table if not exists public.spot_comments (
  id         uuid primary key default gen_random_uuid(),
  spot_id    uuid not null references public.spots (id) on delete cascade,
  author_id  uuid not null references auth.users (id) on delete cascade,
  body       text not null check (char_length(btrim(body)) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index if not exists spot_comments_spot_idx on public.spot_comments (spot_id, created_at desc);

-- Letti da tutti, ma senza l'identificativo dell'autore. Solo spot verificati.
create or replace function public.gw_comments(p_spot uuid, p_viewer uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(x), '[]') from (
    select c.id, c.body, c.created_at, c.author_id is not distinct from p_viewer as mine,
           (select i.name from pk_private.profile_info(c.author_id) i) as author
    from public.spot_comments c join public.spots s on s.id = c.spot_id and s.status = 'verified'
    where c.spot_id = p_spot order by c.created_at desc limit 100) x;
$$;

-- ----------------------------------------------------------------------------
-- File caricati: qui i metadati, il contenuto in un bucket privato.
-- ----------------------------------------------------------------------------
create table if not exists public.user_uploads (
  id         uuid primary key default gen_random_uuid(),
  owner_id   uuid not null references auth.users (id) on delete cascade,
  mime       text not null check (mime in ('image/jpeg', 'image/png', 'image/webp')),
  bytes      int  not null check (bytes between 1 and 5242880),
  created_at timestamptz not null default now()
);
create index if not exists user_uploads_owner_idx on public.user_uploads (owner_id);

create or replace function public.gw_upload_create(p_user uuid, p_mime text, p_bytes int)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare new_id uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended('upload:' || p_user, 0));
  if (select count(*) from public.user_uploads where owner_id = p_user) >= 50 then return null; end if;
  insert into public.user_uploads (owner_id, mime, bytes) values (p_user, p_mime, p_bytes)
  returning id into new_id;
  return new_id;
end $$;

create or replace function public.gw_upload_delete(p_id uuid)
returns void
language sql security definer set search_path = ''
as $$ delete from public.user_uploads where id = p_id; $$;

-- ----------------------------------------------------------------------------
-- Ordini: il prezzo lo mette il database, lo stato lo cambia solo un admin.
-- Nessun prodotto viene creato qui: i prezzi li decide una persona.
-- ----------------------------------------------------------------------------
create table if not exists public.shop_products (
  id          text primary key check (id ~ '^[a-z0-9-]{1,40}$'),
  name        text not null,
  price_cents int  not null check (price_cents > 0),
  currency    text not null default 'EUR',
  active      boolean not null default false
);
create table if not exists public.shop_orders (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references auth.users (id) on delete cascade,
  product_id   text not null references public.shop_products (id),
  amount_cents int  not null,
  currency     text not null,
  status       text not null default 'pending' check (status in ('pending', 'paid', 'cancelled')),
  created_at   timestamptz not null default now(),
  decided_by   uuid,
  decided_at   timestamptz
);
create index if not exists shop_orders_user_idx on public.shop_orders (user_id);

create or replace function public.gw_order_create(p_user uuid, p_product text)
returns jsonb
language sql security definer set search_path = ''
as $$
  insert into public.shop_orders as o (user_id, product_id, amount_cents, currency)
  select p_user, p.id, p.price_cents, p.currency from public.shop_products p
  where p.id = p_product and p.active
  returning jsonb_build_object('id', o.id, 'amount_cents', o.amount_cents,
                               'currency', o.currency, 'status', o.status);
$$;

-- Il controllo del ruolo è anche qui, non solo nel gateway.
create or replace function public.gw_order_decide(p_admin uuid, p_order uuid, p_status text)
returns boolean
language plpgsql security definer set search_path = ''
as $$
begin
  if not exists (select 1 from pk_private.profile_info(p_admin) i where i.role = 'admin' and not i.banned) then
    raise exception 'non autorizzato' using errcode = '42501';
  end if;
  update public.shop_orders set status = p_status, decided_by = p_admin, decided_at = now()
  where id = p_order and status = 'pending' and p_status in ('paid', 'cancelled');
  if found then perform public.gw_event(p_admin, 'ordine_' || p_status, p_order::text); end if;
  return found;
end $$;

create or replace function public.gw_admin_overview(p_admin uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not exists (select 1 from pk_private.profile_info(p_admin) i where i.role = 'admin' and not i.banned) then
    raise exception 'non autorizzato' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'orders', coalesce((select jsonb_agg(x) from (
      select o.id, o.product_id, o.amount_cents, o.currency, o.status, o.created_at,
             (select i.name from pk_private.profile_info(o.user_id) i) as customer
      from public.shop_orders o order by (o.status = 'pending') desc, o.created_at desc limit 50) x), '[]'),
    'events', coalesce((select jsonb_agg(x) from (
      select e.kind, e.at, (select i.name from pk_private.profile_info(e.user_id) i) as who
      from pk_private.events e
      where e.kind in ('accesso_fallito_5', 'avviso_non_ero_io', 'password_cambiata')
      order by e.at desc limit 50) x), '[]'));
end $$;

-- ----------------------------------------------------------------------------
-- Pulizia giornaliera: i dati di sicurezza non si tengono per sempre.
-- ----------------------------------------------------------------------------
create or replace function public.gw_cleanup()
returns void
language sql security definer set search_path = ''
as $$
  delete from pk_private.rate_limits where window_start < now() - interval '2 days';
  delete from pk_private.login_attempts where at < now() - interval '30 days';
  delete from pk_private.one_time_tokens where expires_at < now() - interval '1 day';
  delete from pk_private.security_alerts where expires_at < now() - interval '30 days';
  delete from pk_private.sessions where expires_at < now() or revoked_at < now() - interval '30 days';
  delete from pk_private.account_blocks where until < now();
  delete from pk_private.events where at < now() - interval '180 days';
$$;

-- ----------------------------------------------------------------------------
-- Le funzioni gw_* le esegue solo il server. Supabase concede EXECUTE a
-- anon e authenticated su ogni funzione nuova di `public`: va tolto a mano.
-- ----------------------------------------------------------------------------
do $$
declare f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p
           join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'gw\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;

-- ============================================================================
-- "Ognuno vede solo le proprie azioni", sulle tabelle che esistono davvero.
--
-- Le policy delle tabelle create a mano in produzione non sono note. Per
-- questo si aggiunge una policy RESTRICTIVE: PostgreSQL la mette in AND con
-- tutte le altre, quindi stringe senza dover sapere, né cancellare, cosa c'è.
-- ============================================================================
do $$
declare
  t record;
  col text;
begin
  for t in select * from (values
      ('profiles',                 array['id']),
      ('spot_likes',               array['user_id']),
      ('post_likes',               array['user_id']),
      ('post_saves',               array['user_id']),
      ('ratings',                  array['user_id']),
      ('video_progress',           array['user_id']),
      ('entitlements',             array['user_id']),
      ('blocked_users',            array['blocker_id', 'user_id']),
      ('reports',                  array['reporter_id', 'user_id']),
      ('safety_acknowledgements',  array['user_id']),
      ('member_profiles',          array['user_id']),
      ('legal_acceptances',        array['user_id']),
      ('instructor_certifications', array['user_id']),
      ('experience_quiz_attempts', array['user_id']),
      ('spot_comments',            array['author_id']),
      ('user_uploads',             array['owner_id']),
      ('shop_orders',              array['user_id'])
    ) v(name, owner_cols)
  loop
    if to_regclass('public.' || t.name) is null then continue; end if;
    select c into col from unnest(t.owner_cols) c
    where exists (select 1 from information_schema.columns i
                  where i.table_schema = 'public' and i.table_name = t.name and i.column_name = c)
    limit 1;
    if col is null then
      raise warning 'Tabella %: colonna del proprietario non riconosciuta, policy NON applicata', t.name;
      continue;
    end if;
    execute format('alter table public.%I enable row level security', t.name);
    execute format('drop policy if exists "0012 solo il titolare o un admin" on public.%I', t.name);
    execute format('create policy "0012 solo il titolare o un admin" on public.%1$I
                    as restrictive for all to anon, authenticated
                    using (%2$I = (select auth.uid()) or (select pk_private.is_admin()))
                    with check (%2$I = (select auth.uid()) or (select pk_private.is_admin()))', t.name, col);
    execute format('drop policy if exists "0012 il titolare legge le sue righe" on public.%I', t.name);
    execute format('create policy "0012 il titolare legge le sue righe" on public.%I
                    for select to authenticated
                    using (%I = (select auth.uid()) or (select pk_private.is_admin()))', t.name, col);
    execute format('revoke all on public.%I from anon', t.name);
  end loop;
end $$;

-- Commenti: si scrive e si cancella solo a proprio nome.
drop policy if exists "0012 commento a proprio nome" on public.spot_comments;
create policy "0012 commento a proprio nome" on public.spot_comments
  for insert to authenticated with check (author_id = (select auth.uid()));
drop policy if exists "0012 cancello i miei commenti" on public.spot_comments;
create policy "0012 cancello i miei commenti" on public.spot_comments
  for delete to authenticated using (author_id = (select auth.uid()) or (select pk_private.is_admin()));
revoke insert, update, delete, truncate on public.spot_comments from authenticated;
grant insert (spot_id, author_id, body), delete on public.spot_comments to authenticated;

-- Ordini, prodotti e file: dal client si legge soltanto.
alter table public.shop_products enable row level security;
drop policy if exists "0012 prodotti attivi" on public.shop_products;
create policy "0012 prodotti attivi" on public.shop_products
  for select to anon, authenticated using (active);
revoke insert, update, delete, truncate on public.shop_products from anon, authenticated;
revoke insert, update, delete, truncate on public.shop_orders, public.user_uploads from authenticated;

-- Spot: chi li propone non può pubblicarli da solo né firmarsi la verifica.
drop policy if exists "0012 spot nuovi solo in attesa" on public.spots;
create policy "0012 spot nuovi solo in attesa" on public.spots
  as restrictive for insert to anon, authenticated
  with check ((status = 'pending' and verified_by is null and verified_at is null) or (select pk_private.is_admin()));
drop policy if exists "0012 spot pubblicati solo da un admin" on public.spots;
create policy "0012 spot pubblicati solo da un admin" on public.spots
  as restrictive for update to anon, authenticated
  using (status = 'pending' or (select pk_private.is_admin()))
  with check ((status = 'pending' and verified_by is null and verified_at is null) or (select pk_private.is_admin()));

-- Chat: i messaggi li legge solo chi è dentro, admin escluso, e nessuno scrive
-- a nome di un altro. I nomi dei compagni si leggono da chat_peer_names(),
-- senza aprire i loro profili.
do $$
declare members text; chat_col text; sender text;
begin
  if to_regclass('public.chat_members') is not null then
    members := 'chat_members'; chat_col := 'chat_id';
  elsif to_regclass('public.conversation_members') is not null then
    members := 'conversation_members'; chat_col := 'conversation_id';
  else return;
  end if;
  execute format($f$
    create or replace function public.chat_peer_names()
    returns table (user_id uuid, name text)
    language sql stable security definer set search_path = ''
    as $b$
      select distinct other.user_id, i.name
      from public.%1$I mine join public.%1$I other on other.%2$I = mine.%2$I
      cross join lateral pk_private.profile_info(other.user_id) i
      where mine.user_id = auth.uid()
    $b$ $f$, members, chat_col);
  execute format($f$
    create or replace function pk_private.in_chat(p_chat uuid)
    returns boolean language sql stable security definer set search_path = ''
    as $b$ select exists (select 1 from public.%1$I m where m.%2$I = p_chat and m.user_id = auth.uid()) $b$
  $f$, members, chat_col);
  execute 'revoke all on function pk_private.in_chat(uuid) from public';
  execute 'grant execute on function pk_private.in_chat(uuid) to authenticated';
  execute format('alter table public.%I enable row level security', members);
  execute format('drop policy if exists "0012 solo i membri" on public.%I', members);
  execute format('create policy "0012 solo i membri" on public.%I as restrictive for select to anon, authenticated
                  using (user_id = (select auth.uid()) or pk_private.in_chat(%I))', members, chat_col);
  execute format('revoke all on public.%I from anon', members);
  if to_regclass('public.messages') is not null then
    select column_name into sender from information_schema.columns
    where table_schema = 'public' and table_name = 'messages' and column_name in ('sender_id', 'author_id') limit 1;
    execute 'alter table public.messages enable row level security';
    execute 'revoke all on public.messages from anon';
    execute 'drop policy if exists "0012 solo i membri" on public.messages';
    execute format('create policy "0012 solo i membri" on public.messages as restrictive for all to anon, authenticated
                    using (pk_private.in_chat(%1$I)) with check (pk_private.in_chat(%1$I) and %2$I = (select auth.uid()))', chat_col, sender);
  end if;
  execute 'revoke all on function public.chat_peer_names() from public, anon';
  execute 'grant execute on function public.chat_peer_names() to authenticated';
end $$;

-- Nessuno si promuove da solo, e nessuno si toglie un ban: vale qualunque
-- siano i privilegi di colonna già presenti.
create or replace function pk_private.guard_profile()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if current_user not in ('anon', 'authenticated') or pk_private.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if coalesce(to_jsonb(new) ->> 'role', 'user') in ('admin', 'instructor', 'moderator') then
      raise exception 'ruolo non modificabile' using errcode = '42501';
    end if;
  elsif to_jsonb(new) ->> 'role' is distinct from to_jsonb(old) ->> 'role'
     or to_jsonb(new) ->> 'banned' is distinct from to_jsonb(old) ->> 'banned' then
    raise exception 'ruolo e ban non modificabili' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists guard_profile on public.profiles;
create trigger guard_profile before insert or update on public.profiles
  for each row execute function pk_private.guard_profile();

-- Bucket privato, con tipo e peso verificati anche dallo storage. Un avviso
-- elenca i bucket pubblici già presenti: vanno guardati a mano.
do $$
declare b text;
begin
  if to_regclass('storage.buckets') is null then
    raise notice 'Storage assente (ambiente di prova): bucket non creato';
    return;
  end if;
  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('pk-uploads', 'pk-uploads', false, 5242880, array['image/jpeg', 'image/png', 'image/webp'])
  on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;
  for b in select id from storage.buckets where public loop
    raise warning 'Bucket PUBBLICO da controllare: %', b;
  end loop;
end $$;
