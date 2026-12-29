#!/usr/bin/env bash
# Tests migrar.sh (without Oracle) in a scratch database that is dropped at the end.
# usage: sql/test/migrar_test.sh   (IFREO_DB: local IFREO database to copy the schema from, default ifreo)
set -euo pipefail
cd "$(dirname "$0")/../.."
export PGDATABASE="sir_test_migrar_$$"
export OUT_DIR; OUT_DIR=$(mktemp -d)
export LOCAL_ENV="$OUT_DIR/local.env"  # never the real one: it may point to a server
export DUMP_DIR="$OUT_DIR/dump"; mkdir "$DUMP_DIR"
run() { psql -X -q -v ON_ERROR_STOP=1 "$@"; }
count() { run -At -c "SELECT count(*) || ' ' || coalesce(max(id), 0) FROM service_record.registro_servicio"; }
refuses() {  # $1 = expected message, $2 = answer to the question, rest = command
  local message=$1 answer=$2 out; shift 2
  if out=$(echo "$answer" | "$@" 2>&1); then echo "accepted, expected: $message" >&2; exit 1; fi
  [[ $out == *"$message"* ]] || { echo "expected: $message; got: $out" >&2; exit 1; }
}

createdb "$PGDATABASE"
trap 'dropdb --if-exists "$PGDATABASE"; rm -r "$OUT_DIR"' EXIT

refuses "It must be local" "" env PGHOST=172.17.0.1 ./migrar.sh
refuses "there is no .dmp file" "" ./migrar.sh
touch "$DUMP_DIR/a.dmp" "$DUMP_DIR/b.DMP"
refuses "leave only one .dmp file" "" ./migrar.sh
refuses "has no IFREO tables" "" ./migrar.sh --solo-cargar

pg_dump -s -x -O -N 'sir_*' "${IFREO_DB:-ifreo}" | run >/dev/null
refuses "there is no SIR data in sir_raw" "" ./migrar.sh --solo-cargar
pg_dump -a -x -O --disable-triggers -t catalogs.secciones -t catalogs.origen -t catalogs.oficinasm -t catalogs.tipo_interesado \
    -t catalogs.tipo_solicitante -t catalogs.tipo_notario -t catalogs.tipo_documento "${IFREO_DB:-ifreo}" | run >/dev/null
run -1 -f sql/00_esquemas.sql
for f in 10_validacion 20_carga 40_documentos; do run -c "SET client_min_messages = warning" -f "sql/test/${f}_fixture.sql" >/dev/null; done
empty=$(count)
refuses "cancelled, nothing changed" "otra" ./migrar.sh --solo-cargar
refuses "an application is connected" "" env PGAPPNAME="PostgreSQL JDBC Driver" ./migrar.sh --solo-cargar
[ "$(count)" = "$empty" ] || { echo "a refused run changed data" >&2; exit 1; }
echo "OK refusals"

echo "$PGDATABASE" | ./migrar.sh --solo-cargar >/dev/null
first=$(count)
[ "$first" != "$empty" ] || { echo "nothing was loaded" >&2; exit 1; }
echo "$PGDATABASE" | ./migrar.sh --solo-cargar >/dev/null
second=$(count)
[ "${first% *}" = "${second% *}" ] && [ "$first" != "$second" ] || { echo "reload: $first -> $second" >&2; exit 1; }
echo "OK load and reload"

# A failure at the very end leaves the previous load in place.
run -c "CREATE FUNCTION public.falla() RETURNS trigger LANGUAGE plpgsql AS \$\$ BEGIN NEW.nombre_archivo := 'x'; RETURN NEW; END \$\$" \
    -c "CREATE TRIGGER falla BEFORE INSERT ON service_record.tramite_documentos FOR EACH ROW EXECUTE FUNCTION public.falla()"
refuses "FAILED. IFREO keeps the SIR records it had before" "$PGDATABASE" ./migrar.sh --solo-cargar
[ "$(count)" = "$second" ] || { echo "a failed run changed data" >&2; exit 1; }
run -c "SET client_min_messages = warning" -c "DROP FUNCTION public.falla CASCADE"

run -c "DELETE FROM sir_migracion.migracion WHERE registro_servicio_id = (SELECT min(registro_servicio_id) FROM sir_migracion.migracion)"
refuses "could duplicate them" "" ./migrar.sh --solo-cargar
echo "OK failed run and foreign load"
