#!/usr/bin/env bash
# Runs every SQL test in a scratch database that is dropped at the end.
# usage: sql/test/run.sh   (IFREO_DB: local IFREO database to copy the schema from, default ifreo)
set -euo pipefail
cd "$(dirname "$0")/.."
DB="sir_test_$$"
run() { psql -X -q -v ON_ERROR_STOP=1 -d "$DB" "$@"; }

createdb "$DB"
trap 'dropdb --if-exists "$DB"' EXIT
pg_dump -s -x -O -N 'sir_*' "${IFREO_DB:-ifreo}" | run >/dev/null

run -1 -f 00_esquemas.sql
run -1 -f 00_esquemas.sql
run -f test/00_esquemas_test.sql

run -f test/10_validacion_fixture.sql
run -1 -f 10_validacion.sql >/dev/null
run -f test/10_validacion_test.sql
# A solved finding survives a second run and nothing is duplicated.
run -c "UPDATE sir_migracion.incidencias SET solventado = true WHERE codigo = 'fecha_menor_1900'"
before=$(run -At -c "SELECT count(*) FROM sir_migracion.incidencias")
run -1 -f 10_validacion.sql >/dev/null
run -f test/10_validacion_test.sql
after=$(run -At -c "SELECT count(*) FROM sir_migracion.incidencias")
solved=$(run -At -c "SELECT count(*) FROM sir_migracion.incidencias WHERE solventado")
[ "$before" = "$after" ] && [ "$solved" = 1 ] || { echo "rerun changed findings: $before -> $after, solved $solved" >&2; exit 1; }
echo "OK rerun"
