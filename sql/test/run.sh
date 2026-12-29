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
    -t catalogs.tipo_solicitante -t catalogs.tipo_notario -t catalogs.tipo_documento "${IFREO_DB:-ifreo}" | run >/dev/null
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

# Rollback: any use of a loaded record by the application stops it. Each change runs
# in the same transaction as the rollback, so a refusal also undoes the change.
R="(SELECT registro_servicio_id FROM sir_migracion.migracion WHERE tabla_origen = 'imxoperacion' AND id_gabinete = 3)"  # multi-operation
B="(SELECT registro_servicio_id FROM sir_migracion.migracion WHERE tabla_origen = 'imxlibros01' AND id_gabinete = 1)"   # book
APP="(SELECT id FROM service_record.registro_servicio WHERE folio = 'APP-1')"
OFF="SET LOCAL session_replication_role = replica"  # only to skip parent rows that do not matter here
RELLENO="CREATE FUNCTION pg_temp.relleno(t text) RETURNS TABLE (relleno jsonb) LANGUAGE sql AS \$\$
    SELECT coalesce(jsonb_object_agg(column_name, CASE WHEN data_type = 'boolean' THEN 'true' WHEN data_type ~ 'time|date' THEN '\"2020-01-01\"' ELSE '\"1\"' END::jsonb), '{}')
    FROM information_schema.columns WHERE table_schema = 'service_record' AND table_name = t AND is_nullable = 'NO'
      AND column_name NOT IN ('registro_servicio_id', 'background_id', 'record_id_baja') \$\$"
refuses() {
    local out
    if out=$(run -1 -c "$RELLENO" -c "$OFF" -c "$2" -c "SET LOCAL session_replication_role = origin" -f 90_revertir_carga.sql 2>&1); then echo "rollback accepted: $1" >&2; exit 1; fi
    [[ $out == *"nothing was deleted"* ]] || { echo "$1: $out" >&2; exit 1; }
}
S=service_record
refuses "record edited"       "UPDATE $S.registro_servicio SET version = 1 WHERE id = $B"
refuses "record deactivated"  "UPDATE $S.registro_servicio SET activo = NOT activo WHERE id = $B"
refuses "party added"         "INSERT INTO $S.interesado (registro_servicio_id, nombre) VALUES ($B, 'NEW')"
refuses "party edited"        "UPDATE $S.interesado SET nombre = 'NEW' WHERE registro_servicio_id = $B"
refuses "party deleted"       "DELETE FROM $S.interesado WHERE registro_servicio_id = $B"
refuses "payment added"       "INSERT INTO $S.pago (registro_servicio_id, folio) VALUES ($B, 'NEW')"
refuses "antecedent added"    "INSERT INTO $S.antecedentes (registro_servicio_id, tomo) VALUES ($B, 'NEW')"
refuses "property edited"     "UPDATE $S.propiedad SET calle = 'NEW' WHERE id = (SELECT propiedad_id FROM $S.registro_servicio WHERE id = $B)"
refuses "applicant edited"    "UPDATE $S.solicitante SET nombre = 'NEW' WHERE id = (SELECT solicitante_id FROM $S.registro_servicio WHERE id = $B)"
refuses "operation edited"    "UPDATE $S.datos_operacion SET estatus_id = 1 WHERE registro_servicio_id = $R"
refuses "linked antecedent"   "INSERT INTO $S.antecedentes (registro_servicio_id, antecedente_registro_id) VALUES ($APP, $B)"
refuses "shared property"     "UPDATE $S.registro_servicio SET propiedad_id = (SELECT propiedad_id FROM $S.registro_servicio WHERE id = $B) WHERE id = $APP"
refuses "assignment (no FK)"  "INSERT INTO $S.registro_servicio_asignacion SELECT (jsonb_populate_record(NULL::$S.registro_servicio_asignacion, jsonb_build_object('registro_servicio_id', $B) || relleno)).* FROM pg_temp.relleno('registro_servicio_asignacion')"
refuses "incident (array)"    "INSERT INTO $S.incidencias SELECT (jsonb_populate_record(NULL::$S.incidencias, jsonb_build_object('record_id_baja', jsonb_build_array($B)) || relleno)).* FROM pg_temp.relleno('incidencias')"
refuses "antecedent report"   "INSERT INTO $S.reporte_antecedente SELECT (jsonb_populate_record(NULL::$S.reporte_antecedente, jsonb_build_object('background_id', (SELECT min(id) FROM $S.antecedentes)) || relleno)).* FROM pg_temp.relleno('reporte_antecedente')"
if run -1 -v lote=999999 -f 90_revertir_carga.sql >/dev/null 2>&1; then echo "rollback accepted an unknown batch" >&2; exit 1; fi

# Without -1 nor ON_ERROR_STOP the scripts must not do half of the work.
control() { content; run -At -c "SELECT count(*), count(*) FILTER (WHERE estado = 'terminado') FROM sir_migracion.lote" -c "SELECT count(*) FROM sir_migracion.migracion" \
    -c "SELECT count(*) FROM sir_migracion.incidencias"; }
before=$(control)
for f in 10_validacion 20_carga 90_revertir_carga; do psql -X -q -d "$DB" -f $f.sql >/dev/null 2>&1 || true; done
[ "$(control)" = "$before" ] || { echo "a script without -1 changed data" >&2; diff <(echo "$before") <(control) >&2; exit 1; }
[ "$(content)" = "$loaded" ] || { echo "a refused rollback changed data" >&2; exit 1; }
echo "OK refusals"

# Reconciliation: clean now, and it notices every kind of damage.
run -1 -f 80_conciliacion.sql >/dev/null
detects() { if run -1 -c "$OFF" -c "$2" -f 80_conciliacion.sql >/dev/null 2>&1; then echo "reconciliation missed: $1" >&2; exit 1; fi; }
detects "act"          "UPDATE $S.propiedad SET acto_contrato_id = NULL"
detects "reserva"      "UPDATE $S.propiedad SET reserva_id = NULL"
detects "contract"     "UPDATE $S.datos_operacion SET fecha_prelacion = NULL"
detects "active"       "UPDATE $S.registro_servicio SET activo = NOT activo WHERE id = $B"
detects "inscription"  "UPDATE $S.registro_servicio SET finscripcion = NULL"
detects "priority"     "UPDATE $S.registro_servicio SET fecha_prelacion = NULL"
detects "notary"       "UPDATE $S.registro_servicio SET solicitante_id = NULL"
detects "party type"   "UPDATE $S.interesado SET tipo_interesado_id = 9"
detects "amount"       "UPDATE $S.pago SET monto = 1"
detects "antecedents"  "DELETE FROM $S.antecedentes"
detects "children"     "DELETE FROM $S.datos_operacion"
detects "subdivision"  "DELETE FROM $S.subdivision"
detects "lost record"  "DELETE FROM $S.registro_servicio WHERE id = $B"
echo "OK reconciliation"

# Antecedents: links, a second run changes nothing, and earlier application changes stay visible.
out=$(run -1 -c "INSERT INTO $S.interesado (registro_servicio_id, nombre) SELECT registro_servicio_id, 'NEW' FROM sir_migracion.migracion WHERE tabla_origen = 'imxoperacion' AND id_gabinete = 20" \
    -f 30_antecedentes.sql -f 90_revertir_carga.sql 2>&1) && { echo "linking hid an application change" >&2; exit 1; }
[[ $out == *"1 loaded records changed"* ]] || { echo "$out" >&2; exit 1; }
run -1 -f 30_antecedentes.sql >/dev/null
run -f test/30_antecedentes_test.sql
links() { run -At -c "SELECT id, antecedente_registro_id FROM service_record.antecedentes ORDER BY 1" -c "SELECT sum(huella) FROM sir_migracion.migracion"; }
before=$(links); run -1 -f 30_antecedentes.sql >/dev/null
[ "$(links)" = "$before" ] || { echo "second linking changed data" >&2; exit 1; }
run -1 -f 80_conciliacion.sql >/dev/null
detects "wrong link"   "UPDATE $S.antecedentes SET antecedente_registro_id = $APP WHERE antecedente_registro_id IS NOT NULL"
# 43 and 44 name each other. One of them is linked by hand and both findings are solved: the other one must stay without link.
rec() { echo "(SELECT registro_servicio_id FROM sir_migracion.migracion WHERE tabla_origen = 'imxlibros01' AND id_gabinete = $1)"; }
out=$(run -1 -c "UPDATE $S.antecedentes SET antecedente_registro_id = $(rec 43) WHERE registro_servicio_id = $(rec 44)" \
    -c "UPDATE sir_migracion.incidencias SET solventado = true WHERE codigo = 'antecedente_circular'" -f 30_antecedentes.sql \
    -c "DO \$\$ BEGIN RAISE EXCEPTION 'links of 43: %', (SELECT count(antecedente_registro_id) FROM $S.antecedentes WHERE registro_servicio_id = $(rec 43)); END \$\$" 2>&1) || true
[[ $out == *"links of 43: 0"* ]] || { echo "rerun linked a pair: $out" >&2; exit 1; }
out=$(run -1 -c "UPDATE $S.antecedentes SET antecedente_registro_id = NULL" -c "UPDATE $S.registro_servicio SET activo = false WHERE id = $(rec 41)" -f 30_antecedentes.sql \
    -c "DO \$\$ BEGIN RAISE EXCEPTION 'links of 41: %', (SELECT count(antecedente_registro_id) FROM $S.antecedentes WHERE registro_servicio_id = $(rec 41)); END \$\$" 2>&1) || true
[[ $out == *"links of 41: 0"* ]] || { echo "linked an inactive record: $out" >&2; exit 1; }
detects "pair"         "UPDATE $S.antecedentes SET antecedente_registro_id = CASE registro_servicio_id WHEN $(rec 43) THEN $(rec 44) ELSE $(rec 43) END WHERE registro_servicio_id IN ($(rec 43), $(rec 44))"
psql -X -q -d "$DB" -f 30_antecedentes.sql >/dev/null 2>&1 && { echo "30 ran without -1" >&2; exit 1; }
[ "$(links)" = "$before" ] || { echo "30 without -1 changed data" >&2; exit 1; }

# Documents: load, reload, reconciliation, refusals and rollback.
run -f test/40_documentos_fixture.sql
undocumented=$(content)
docs() { run -At -c "SELECT * FROM service_record.tramite_documentos ORDER BY id"; }
# Ids of others above the sequence would be taken as part of the batch.
if run -1 -c "INSERT INTO $S.tramite_documentos (id, servicio_id) SELECT i, $APP FROM generate_series(101, 106) i" -f 40_documentos.sql >/dev/null 2>&1; then
    echo "40 accepted ids above the sequence" >&2; exit 1; fi
run -1 -f 40_documentos.sql >/dev/null
run -f test/40_documentos_test.sql
before=$(docs); run -1 -f 40_documentos.sql >/dev/null
[ "$(docs)" = "$before" ] || { echo "second document load wrote rows" >&2; exit 1; }
run -1 -f 85_conciliacion_documentos.sql >/dev/null
D="$S.tramite_documentos"
detects_doc() { if run -1 -c "$2" -f 85_conciliacion_documentos.sql >/dev/null 2>&1; then echo "document reconciliation missed: $1" >&2; exit 1; fi; }
detects_doc "lost page"      "DELETE FROM $D WHERE numero_pagina = 10"
detects_doc "wrong file"     "UPDATE $D SET nombre_archivo = 'x.jpg' WHERE numero_pagina = 10"
detects_doc "wrong record"   "UPDATE $D SET servicio_id = $B WHERE nombre_documento = 'FIRMADO'"
detects_doc "extra page"     "INSERT INTO $D (servicio_id, nombre_documento) VALUES ($B, 'NEW')"
detects_doc "wrong folder"   "UPDATE $D SET ruta_directorio = 'x' WHERE numero_pagina = 10"
detects_doc "date moved"     "UPDATE $D SET fecha_creacion = NULL, fecha_modificacion = fecha_creacion WHERE nombre_documento = 'INSTRUMENTO'"
detects_doc "path split"     "UPDATE $D SET ruta_base = ruta_base || ruta_directorio, ruta_directorio = ''"
detects_doc "double bars"    "UPDATE $D SET ruta_directorio = replace(ruta_directorio, '\\', '\\\\')"
refuses_doc() {
    local out
    if out=$(run -1 -c "$RELLENO" -c "$OFF" -c "$2" -c "SET LOCAL session_replication_role = origin" -f 91_revertir_documentos.sql 2>&1); then echo "document rollback accepted: $1" >&2; exit 1; fi
    [[ $out == *"nothing was deleted"* ]] || { echo "$1: $out" >&2; exit 1; }
}
refuses_doc "page edited"    "UPDATE $D SET nombre_archivo = 'x.jpg' WHERE numero_pagina = 10"
refuses_doc "page deleted"   "DELETE FROM $D WHERE numero_pagina = 10"
refuses_doc "clean version"  "INSERT INTO $S.acervo_versiones SELECT (jsonb_populate_record(NULL::$S.acervo_versiones, relleno || jsonb_build_object('servicio_id', $B, 'nombre_documento', 'Registro'))).* FROM pg_temp.relleno('acervo_versiones')"
refuses "documents still loaded" "SELECT 1"
out=$(run -1 -c "ALTER TABLE $D ADD nueva text" -f 91_revertir_documentos.sql -c "DO \$\$ BEGIN RAISE EXCEPTION 'reverted'; END \$\$" 2>&1) || true
[[ $out == *reverted* ]] || { echo "a new empty column stops the document rollback: $out" >&2; exit 1; }
psql -X -q -d "$DB" -f 00_esquemas.sql >/dev/null 2>&1 && { echo "00 ran without -1" >&2; exit 1; }
for f in 40_documentos 91_revertir_documentos; do psql -X -q -d "$DB" -f $f.sql >/dev/null 2>&1 && { echo "$f ran without -1" >&2; exit 1; }; done
[ "$(docs)" = "$before" ] || { echo "a refused document rollback changed data" >&2; exit 1; }
run -1 -f 91_revertir_documentos.sql >/dev/null
[ "$(content)" = "$undocumented" ] || { echo "document rollback left rows" >&2; exit 1; }
[ "$(run -At -c "SELECT count(*) FROM $D WHERE nombre_documento = 'APP'")" = 1 ] || { echo "document rollback deleted an application row" >&2; exit 1; }
run -1 -f 40_documentos.sql >/dev/null
run -f test/40_documentos_test.sql
run -1 -f 91_revertir_documentos.sql >/dev/null
echo "OK documents"

run -1 -f 90_revertir_carga.sql >/dev/null
[ "$(content)" = "$empty" ] || { echo "rollback left rows:" >&2; diff <(echo "$empty") <(content) >&2; exit 1; }
run -1 -f 20_carga.sql >/dev/null
run -f test/20_carga_test.sql
echo "OK rollback"
