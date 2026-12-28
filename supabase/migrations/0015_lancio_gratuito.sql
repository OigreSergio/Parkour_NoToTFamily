-- ============================================================================
-- 0015 — Lancio gratuito, e chi viene cancellato esce subito.
--
--   1  Tutto gratis (decisione del titolare, 28/12/2026): commenti, voti,
--      proposte, chat e video sono aperti a chi ha un account non bannato. Le
--      policy continuano a chiamare has_entitlement(): per tornare agli accessi
--      a pagamento basta ridefinire le due funzioni sulla tabella entitlements.
--   2  Un account senza profilo non può entrare né restare collegato. Prima
--      contava solo il ban, e cancellare il profilo lasciava la sessione viva.
--
-- Va eseguita dopo 0012, 0013 e 0014. Si può rieseguire.
-- ============================================================================

create or replace function pk_private.is_member()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce((select not i.banned from pk_private.profile_info(auth.uid()) i), false);
$$;
revoke all on function pk_private.is_member() from public;
grant execute on function pk_private.is_member() to anon, authenticated, service_role;

do $$
declare f record;
begin
  -- I nomi dei parametri si leggono dal database: PostgreSQL non permette di cambiarli.
  for f in select p.proname, pg_get_function_arguments(p.oid) as args from pg_proc p
           where p.pronamespace = 'public'::regnamespace and p.proname in ('has_entitlement', 'has_any_entitlement') loop
    execute format('create or replace function public.%I(%s) returns boolean
                    language sql stable security definer set search_path = '''' as $b$ select pk_private.is_member() $b$', f.proname, f.args);
  end loop;
end $$;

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
  if info.role is null or info.banned then return jsonb_build_object('ok', false); end if;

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
  if info.role is null or info.banned then
    update pk_private.sessions set revoked_at = now() where id_hash = p_id_hash;
    return null;
  end if;
  return jsonb_build_object(
    'user_id', s.user_id, 'access_enc', s.access_enc, 'refresh_enc', s.refresh_enc,
    'access_exp', extract(epoch from s.access_exp)::bigint,
    'role', coalesce(info.role, 'user'), 'name', coalesce(info.name, 'atleta'),
    'email', (select u.email from auth.users u where u.id = s.user_id));
end $$;
