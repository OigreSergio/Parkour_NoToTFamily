#!/usr/bin/env bash
# Applica in ordine: stub Supabase, migrazioni, test RLS.
# Uso: PGHOST=... PGUSER=... PGPASSWORD=... PGDATABASE=... ./run_migrations.sh
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
MIG="$DIR/../../migrations"
psql -v ON_ERROR_STOP=1 -q -f "$DIR/00_supabase_stub.sql"
# Le migrazioni che usano PostGIS vanno eseguite così come sono.
for f in "$MIG"/*.sql; do
  echo "== migrazione $(basename "$f")"
  psql -v ON_ERROR_STOP=1 -q -f "$f"
done
psql -v ON_ERROR_STOP=1 -q -f "$DIR/rls_tests.sql"
echo "OK: tutti i test RLS sono passati"
