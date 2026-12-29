#!/usr/bin/env bash
# Tests migrar.sh --servidor (without Oracle). The "server" is another local database that belongs to
# a role without superuser rights. Everything created here is dropped at the end.
# usage: sql/test/servidor_test.sh   (IFREO_DB: local IFREO database to copy the schema from, default ifreo)
set -euo pipefail
cd "$(dirname "$0")/../.."
export PGDATABASE="sir_test_local_$$" PREP_DATABASE="sir_test_prep_$$"
export SERVER_PGHOST=localhost SERVER_PGPORT="${PGPORT:-5432}" SERVER_PGDATABASE="sir_test_servidor_$$" SERVER_PGUSER="sir_test_rol_$$" SERVER_PGPASSWORD=clave-de-prueba
export OUT_DIR; OUT_DIR=$(mktemp -d)
export LOCAL_ENV="$OUT_DIR/local.env"  # never the real one: it may point to a server
ok="$SERVER_PGHOST:$SERVER_PGPORT/$SERVER_PGDATABASE"
run() { psql -X -q -v ON_ERROR_STOP=1 "$@"; }
server() { run -h localhost -U "$SERVER_PGUSER" -d "$SERVER_PGDATABASE" "$@"; }
# Everything in the server except sequences: ids, rows and content.
state() { server -At -c "SELECT count(*), sum(hashtextextended(t::text, 0)) FROM service_record.registro_servicio t
  UNION ALL SELECT count(*), sum(hashtextextended(t::text, 0)) FROM service_record.tramite_documentos t
  UNION ALL SELECT count(*), sum(hashtextextended(t::text, 0)) FROM service_record.interesado t" | tr '\n' ' '; }
prep_exists() { [ "$(run -d postgres -At -c "SELECT count(*) FROM pg_database WHERE datname = '$PREP_DATABASE'")" = 1 ]; }
fail() { echo "$*" >&2; exit 1; }
refuses() {  # $1 = expected message, $2 = answer to the question, rest = command
  local message=$1 answer=$2 out; shift 2
  if out=$(echo "$answer" | "$@" 2>&1); then fail "accepted, expected: $message"; fi
  [[ $out == *"$message"* ]] || fail "expected: $message; got: $out"
}
load() { echo "$ok" | ./migrar.sh "$@" > "$OUT_DIR/run.txt" 2>&1 || { cat "$OUT_DIR/run.txt" >&2; exit 1; }; }

trap 'for d in "$PREP_DATABASE" "${PREP_DATABASE}_copia" "$SERVER_PGDATABASE" "$PGDATABASE"; do dropdb --if-exists --force "$d" 2>/dev/null; done; dropuser --if-exists "$SERVER_PGUSER"; rm -r "$OUT_DIR"' EXIT
createdb "$PGDATABASE"
createuser "$SERVER_PGUSER"
createdb -O "$SERVER_PGUSER" "$SERVER_PGDATABASE"

# The server: IFREO tables, catalogs and three records of the application, no SIR data.
{ pg_dump -s -x -O -N 'sir_*' "${IFREO_DB:-ifreo}"
  pg_dump -a -x -O --disable-triggers -t catalogs.secciones -t catalogs.origen -t catalogs.oficinasm -t catalogs.tipo_interesado \
    -t catalogs.tipo_solicitante -t catalogs.tipo_notario -t catalogs.tipo_documento -t catalogs.categoria_notario -t catalogs.estados -t catalogs.paises -t catalogs.distritos -t catalogs.municipios -t catalogs.regiones "${IFREO_DB:-ifreo}"; } | run >/dev/null
run -1 -f sql/00_esquemas.sql
for f in 10_validacion 20_carga 40_documentos; do run -c "SET client_min_messages = warning" -f "sql/test/${f}_fixture.sql" >/dev/null; done
pg_dump -x -O -N 'sir_*' "$PGDATABASE" | server >/dev/null
server -c "SELECT setval('service_record.registro_servicio_id_seq', 5000000)" \
  -c "INSERT INTO service_record.registro_servicio (origen_id, seccion_id, activo, fecha_registro)
      SELECT (SELECT id FROM catalogs.origen WHERE sistema <> 'SIR' ORDER BY id LIMIT 1), 1, true, now() FROM generate_series(1, 3)" >/dev/null
# This local database has no use for the IFREO tables, only for sir_raw.
run -c "SET client_min_messages = error" -c "DROP SCHEMA service_record CASCADE" -c "DROP SCHEMA sir_migracion CASCADE"
empty=$(state)
own=$(server -At -c "SELECT count(*) FROM service_record.registro_servicio")  # records that are not of SIR

refuses "set SERVER_PGHOST" "" env SERVER_PGHOST= ./migrar.sh --servidor --solo-cargar
refuses "cancelled, nothing changed" "$SERVER_PGHOST/$SERVER_PGDATABASE" ./migrar.sh --servidor --solo-cargar  # the port is part of the name
refuses "was not created by this script" "$ok" env PREP_DATABASE="$SERVER_PGDATABASE" ./migrar.sh --servidor --solo-cargar
run -d "$SERVER_PGDATABASE" -c "ALTER DATABASE \"$SERVER_PGDATABASE\" OWNER TO CURRENT_USER"
refuses "cannot create schemas" "" ./migrar.sh --servidor --solo-cargar
run -d "$SERVER_PGDATABASE" -c "ALTER DATABASE \"$SERVER_PGDATABASE\" OWNER TO \"$SERVER_PGUSER\""
refuses "there is nothing prepared" "$ok" ./migrar.sh --solo-enviar
[ "$(state)" = "$empty" ] || fail "a refused run changed the server"
echo "OK refusals"

# The application stays connected and keeps a record open during the whole load.
( echo "BEGIN; UPDATE service_record.registro_servicio SET folio = folio WHERE id = 5000001; SELECT pg_sleep(60);" |
  PGAPPNAME="PostgreSQL JDBC Driver" server >/dev/null 2>&1 ) & app=$!
load --servidor --solo-cargar
[ "$(run -At -c "SELECT count(*) FROM (SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$SERVER_PGDATABASE' AND application_name LIKE 'PostgreSQL JDBC%') x")" = 1 ] ||
  fail "the application was not connected during the load"
wait $app || true
loaded=$(state)
[ "$(server -At -c "SELECT count(*) = (SELECT count(*) FROM sir_migracion.migracion) + $own AND count(*) > $own FROM service_record.registro_servicio")" = t ] || fail "wrong number of records"
[ "$(server -At -c "SELECT count(*) FROM service_record.registro_servicio WHERE id BETWEEN 5000001 AND 5000003")" = 3 ] || fail "records of the application are gone"
[ "$(server -At -c "SELECT count(*) > 0 FROM sir_migracion.incidencias")" = t ] || fail "the findings were not sent"
[ "$(server -At -c "SELECT count(*) FROM service_record.antecedentes WHERE antecedente_registro_id IS NOT NULL")" -gt 0 ] || fail "antecedents are not linked"
[ "$(server -At -c "SELECT to_regclass('sir_raw.imxoperacion') IS NULL AND to_regclass('sir_staging.registro') IS NULL")" = t ] || fail "working data was sent to the server"
# Every loaded record and document is the same as when it was loaded and compared.
[ "$(server -At -c "SELECT count(*) FROM sir_migracion.migracion m FULL JOIN sir_migracion.huellas(ARRAY(SELECT id FROM sir_migracion.lote)) h
     ON h.registro_id = m.registro_servicio_id WHERE m.huella IS DISTINCT FROM h.huella")" = 0 ] || fail "the content changed on the way"
# The next records of the application get free ids.
server -c "BEGIN" -c "INSERT INTO service_record.registro_servicio (origen_id, seccion_id, activo) VALUES (1, 1, true)" \
  -c "INSERT INTO service_record.interesado (registro_servicio_id, nombre) SELECT max(id), 'x' FROM service_record.registro_servicio" \
  -c "INSERT INTO service_record.tramite_documentos (servicio_id, id_documento) SELECT max(id), 1 FROM service_record.registro_servicio" -c "ROLLBACK"
prep_exists && fail "the preparation database was not deleted"
echo "OK load with the application connected and without superuser rights"

refuses "cannot replace the previous load" "" ./migrar.sh --servidor --solo-cargar
psql -X -q -d postgres -c "ALTER ROLE \"$SERVER_PGUSER\" SUPERUSER"
solved=$(server -At -c "UPDATE sir_migracion.incidencias SET solventado = true WHERE id = (SELECT min(id) FROM sir_migracion.incidencias) RETURNING tabla_origen || id_gabinete || campo || codigo")
load --servidor --solo-cargar
again=$(state)
[ "$(echo "$loaded" | sed 's/|[^ ]*//g')" = "$(echo "$again" | sed 's/|[^ ]*//g')" ] && [ "$loaded" != "$again" ] || fail "reload: $loaded -> $again"
[ "$(server -At -c "SELECT tabla_origen || id_gabinete || campo || codigo FROM sir_migracion.incidencias WHERE solventado")" = "$solved" ] || fail "a solved finding was lost"
echo "OK reload"

# A failure at the very end leaves the server as it was; sending again finishes the work.
server -c "CREATE FUNCTION public.falla() RETURNS trigger LANGUAGE plpgsql AS \$\$ BEGIN RAISE EXCEPTION 'broken'; END \$\$" \
       -c "CREATE TRIGGER falla BEFORE INSERT ON sir_migracion.incidencias FOR EACH ROW EXECUTE FUNCTION public.falla()"
refuses "--solo-enviar" "$ok" ./migrar.sh --servidor --solo-cargar
[ "$(state)" = "$again" ] || fail "a failed send changed the server"
server -c "SET client_min_messages = warning" -c "DROP FUNCTION public.falla CASCADE"
refuses "was prepared for" "" env SERVER_PGHOST=127.0.0.1 ./migrar.sh --solo-enviar

# The ids of the catalogs were taken when the data was prepared.
server -c "UPDATE catalogs.actos SET descripcion_acto = 'OTRO' WHERE id = 3"
refuses "catalogs of" "$ok" ./migrar.sh --solo-enviar
server -c "UPDATE catalogs.actos SET descripcion_acto = 'EMBARGO' WHERE id = 3"
[ "$(state)" = "$again" ] || fail "a send with other catalogs changed the server"

# The local side breaks halfway: without the last tables nothing may be saved.
run -d "$PREP_DATABASE" -c "ALTER TABLE sir_migracion.lote_documentos RENAME TO oculta"
refuses "FAILED" "$ok" ./migrar.sh --solo-enviar
[ "$(state)" = "$again" ] || fail "half a send was saved"
run -d "$PREP_DATABASE" -c "ALTER TABLE sir_migracion.oculta RENAME TO lote_documentos"

# Something else took the ids meanwhile.
next=$(server -At -c "SELECT last_value FROM service_record.registro_servicio_id_seq")
first=$(run -d "$PREP_DATABASE" -At -c "SELECT min(id) FROM service_record.registro_servicio")
server -c "INSERT INTO service_record.registro_servicio (id, origen_id, seccion_id, activo) VALUES ($first, 1, 1, true)"
refuses "ids are already in use" "$ok" ./migrar.sh --solo-enviar
server -c "DELETE FROM service_record.registro_servicio WHERE id = $first"
[ "$(state)" = "$again" ] || fail "a send with taken ids changed the server"

# A send that was cut and the server has not noticed yet: say so instead of waiting without a word.
( echo "SELECT pg_advisory_lock(hashtext('sir_migracion.carga')); SELECT pg_sleep(25);" | PGAPPNAME=envio_cortado server >/dev/null 2>&1 ) & cut=$!
for _ in $(seq 50); do [ "$(run -At -c "SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND granted AND database = (SELECT oid FROM pg_database WHERE datname = '$SERVER_PGDATABASE')")" = 0 ] || break; sleep 0.1; done
refuses "another load is still open" "$ok" ./migrar.sh --solo-enviar
run -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE application_name = 'envio_cortado'" >/dev/null
wait $cut || true
[ "$(state)" = "$again" ] || fail "a send during another one changed the server"

createdb -T "$PREP_DATABASE" "${PREP_DATABASE}_copia"
load --solo-enviar
[ "$(state | sed 's/|[^ ]*//g')" = "$(echo "$again" | sed 's/|[^ ]*//g')" ] && [ "$(state)" != "$again" ] || fail "send again: $again -> $(state)"
[ "$(server -At -c "SELECT last_value >= $next FROM service_record.registro_servicio_id_seq")" = t ] || fail "the sequence went back"
# The connection was lost right after the server saved everything: nothing is sent twice.
sent=$(state)
psql -X -q -d postgres -c "ALTER DATABASE \"${PREP_DATABASE}_copia\" RENAME TO \"$PREP_DATABASE\""
psql -X -q -d postgres -c "COMMENT ON DATABASE \"$PREP_DATABASE\" IS 'temporary, created by sir-migracion/migrar.sh'"  # not copied by createdb -T
load --solo-enviar
grep -q "had already been saved" "$OUT_DIR/run.txt" && [ "$(state)" = "$sent" ] || fail "sent twice"
echo "OK failed send, retry and taken ids"

grep -rq "$SERVER_PGPASSWORD" "$OUT_DIR" && fail "password in the log"
server -c "DELETE FROM sir_migracion.migracion WHERE registro_servicio_id = (SELECT min(registro_servicio_id) FROM sir_migracion.migracion)"
refuses "could duplicate them" "" ./migrar.sh --servidor --solo-cargar
echo "OK foreign load"
