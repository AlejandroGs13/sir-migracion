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

# Load: small catalogs with real rows, so that foreign keys are checked.
pg_dump -a -x -O --disable-triggers -t catalogs.secciones -t catalogs.origen -t catalogs.oficinasm -t catalogs.tipo_interesado \
    -t catalogs.tipo_solicitante -t catalogs.tipo_notario "${IFREO_DB:-ifreo}" | run >/dev/null
run -f test/20_carga_fixture.sql
run -1 -f 10_validacion.sql >/dev/null
content() { run -At -c "SELECT relname || ' ' || (xpath('/row/c/text()', query_to_xml('SELECT count(*) c FROM service_record.' || relname, false, true, '')))[1]
    FROM pg_class WHERE relnamespace = 'service_record'::regnamespace AND relkind = 'r' ORDER BY 1"; }
empty=$(content)
run -1 -v tabla=imxac -f 20_carga.sql >/dev/null   # one table alone, then the rest
[ "$(run -At -c "SELECT string_agg(DISTINCT tabla_origen, ',') FROM sir_migracion.migracion")" = imxac ] || { echo "tabla filter ignored" >&2; exit 1; }
run -1 -f 20_carga.sql >/dev/null
run -f test/20_carga_test.sql
loaded=$(content)
run -1 -f 20_carga.sql >/dev/null
[ "$(content)" = "$loaded" ] || { echo "second load wrote rows" >&2; exit 1; }
echo "OK reload"

# Rollback: refuses records already used by the application, else leaves no trace.
used="FROM sir_migracion.migracion m WHERE m.registro_servicio_id = r.id AND m.tabla_origen = 'imxac'"
run -c "UPDATE service_record.registro_servicio r SET version = 1 $used"
if run -1 -f 90_revertir_carga.sql >/dev/null 2>&1; then echo "rollback deleted an edited record" >&2; exit 1; fi
run -c "UPDATE service_record.registro_servicio r SET version = 0 $used"
run -c "INSERT INTO service_record.antecedentes (registro_servicio_id, antecedente_registro_id)
        SELECT a.id, m.registro_servicio_id FROM service_record.registro_servicio a, sir_migracion.migracion m WHERE a.folio = 'APP-1' AND m.tabla_origen = 'imxac'"
if run -1 -f 90_revertir_carga.sql >/dev/null 2>&1; then echo "rollback deleted a referenced record" >&2; exit 1; fi
run -c "DELETE FROM service_record.antecedentes a USING service_record.registro_servicio r WHERE r.id = a.registro_servicio_id AND r.folio = 'APP-1'"
[ "$(content)" = "$loaded" ] || { echo "a refused rollback changed data" >&2; exit 1; }
run -1 -f 90_revertir_carga.sql >/dev/null
[ "$(content)" = "$empty" ] || { echo "rollback left rows:" >&2; diff <(echo "$empty") <(content) >&2; exit 1; }
run -1 -f 20_carga.sql >/dev/null
run -f test/20_carga_test.sql
echo "OK rollback"
