#!/usr/bin/env bash
# Unisce in un file solo ciò che va eseguito sul database di produzione:
# migrazioni 0012-0018, spot, video e controllo finale. Si può rieseguire.
#
# Uso: bash scripts/production_sql.sh > pkfamily.sql   (poi SQL Editor → Run)
set -euo pipefail
cd "$(dirname "$0")/.."
echo "-- PkFAMILY: tutto il database in un file solo."
echo "-- Tutto o niente: se qualcosa va storto, il database resta com'era."
echo "begin;"
cat supabase/migrations/001[2-8]_*.sql
python3 scripts/spots_import_sql.py
python3 scripts/videos_import_sql.py
cat <<'SQL'
commit;

-- Controllo finale: una riga sola. I primi sei valori devono essere "true".
select
  not has_column_privilege('anon', 'public.profiles', 'role', 'select')               as ruoli_nascosti,
  exists (select 1 from pg_trigger where tgname = 'guard_profile')                    as ban_e_ruoli_bloccati,
  not has_function_privilege('anon', 'public.gw_user_by_email(text)', 'execute')      as funzioni_chiuse,
  exists (select 1 from pg_policies where policyname = '0016 niente spot senza account')
    and public.current_safety_notice_version() = 'v2'                                 as mappa_con_account_e_avvisi,
  not exists (select 1 from pg_class c where c.relnamespace = 'public'::regnamespace
              and c.relkind = 'r' and not c.relrowsecurity)                           as tabelle_protette,
  has_function_privilege('service_role', 'public.gw_maintenance()', 'execute')        as server_pronto,
  (select count(*) from public.spots)                                                 as spot,
  (select count(distinct country) from public.spots)                                  as paesi,
  (select count(*) from public.videos)                                                as video;
SQL
