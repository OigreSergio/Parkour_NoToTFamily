#!/usr/bin/env bash
# Prova le migrazioni due volte: sullo schema del repository e su uno con la
# forma di quello di produzione. 0012 viene applicata due volte di fila, per
# dimostrare che si può rieseguire.
# Uso: PGHOST=... PGUSER=... PGPASSWORD=... PGDATABASE=... ./run_migrations.sh
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
MIG="$DIR/../../migrations"
run() { psql -v ON_ERROR_STOP=1 -q -f "$1"; }

# Database creato da zero: l'immagine postgis/postgis installa l'estensione in
# `public` nel database iniziale, mentre Supabase la tiene in `extensions`.
psql -d postgres -q -c "drop database if exists $PGDATABASE" -c "create database $PGDATABASE template template1"
run "$DIR/00_supabase_stub.sql"
for f in "$MIG"/*.sql; do
  # Da 0016 a 0018 usano tabelle che esistono solo in produzione.
  [[ "$f" == *001[678]* ]] && continue
  echo "== migrazione $(basename "$f")"; run "$f"
done
run "$MIG/0012_accesso_sicuro.sql"
run "$MIG/0013_schema_reale.sql"
run "$DIR/rls_tests.sql"

psql -d postgres -q -c "drop database if exists ${PGDATABASE}_prod" -c "create database ${PGDATABASE}_prod"
export PGDATABASE="${PGDATABASE}_prod"
run "$DIR/00_supabase_stub.sql"
run "$DIR/10_schema_produzione.sql"
for _ in 1 2; do
  cat "$MIG/0012_accesso_sicuro.sql" "$MIG/0013_schema_reale.sql" "$MIG/0014_spot_del_mondo.sql" "$MIG/0015_lancio_gratuito.sql" "$MIG/0016_app.sql" "$MIG/0017_avvisi.sql" "$MIG/0018_livelli_video.sql" | psql -v ON_ERROR_STOP=1 -q -1
done
run "$DIR/20_test_0012.sql"
# Due volte: la seconda non deve aggiungere niente.
python3 "$DIR/../../../scripts/spots_import_sql.py" > /tmp/import_spot.sql
run /tmp/import_spot.sql
run /tmp/import_spot.sql
test "$(psql -At -c "select count(*) from public.spots")" = 1706
echo "OK: tutti i test RLS sono passati"
