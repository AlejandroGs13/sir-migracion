-- Phase 2: loads the validated rows into IFREO (sir_staging -> service_record).
-- Can be run again: rows already in sir_migracion.migracion are skipped, never updated.
-- To load corrected data, revert first (90_revertir_carga.sql).
-- Usage: psql -X -1 -v ON_ERROR_STOP=1 [-v tabla=imxac] -f sql/20_carga.sql
--
-- Same result as the previous Flyway procedures (V240) except for the defects
-- listed in docs/contexto-negocio.md.

\set ON_ERROR_STOP on
SAVEPOINT exige_transaccion;  -- fails here, before any change, when -1 is missing
SET client_min_messages = warning;
SET work_mem = '256MB';
\if :{?tabla}
\else
    \set tabla ''
\endif

-- Two loads at the same time would duplicate records.
SELECT pg_advisory_xact_lock(hashtext('sir_migracion.carga'));

CREATE TEMP TABLE lote_actual ON COMMIT DROP AS
WITH nuevo AS (
    INSERT INTO sir_migracion.lote (fase, tabla_origen)
    SELECT 'carga', nombre FROM sir_migracion.tabla_origen WHERE :'tabla' IN ('', nombre)
    RETURNING id, tabla_origen
)
SELECT * FROM nuevo;
SELECT 1 / count(*) AS tabla_existe FROM lote_actual;  -- division by zero: unknown table name

-- ------------------------------------------- rows to load, with their new ids

CREATE TEMP TABLE carga ON COMMIT DROP AS
SELECT s.*, l.id AS lote_id, x.fila,
       nextval('service_record.registro_servicio_id_seq')::int AS servicio_id,
       CASE WHEN s.notario_id IS NOT NULL THEN nextval('service_record.solicitante_id_seq')::int END AS solicitante_id,
       CASE WHEN s.seccion_id IN (1, 2, 4, 6) THEN nextval('service_record.propiedad_id_seq')::int END AS propiedad_id,
       CASE WHEN s.seccion_id = 3 THEN nextval(pg_get_serial_sequence('service_record.datos_arrendamiento', 'id')) END AS arrendamiento_id,
       CASE WHEN s.seccion_id = 5 THEN nextval(pg_get_serial_sequence('service_record.datos_sentencia', 'id')) END AS sentencia_id,
       CASE WHEN s.seccion_id = 7 THEN nextval(pg_get_serial_sequence('service_record.datos_anotacion_marginal', 'id')) END AS anotacion_id,
       CASE WHEN s.seccion_id = 9 THEN nextval(pg_get_serial_sequence('service_record.multiple_operaciones', 'id')) END AS multiple_id,
       CASE WHEN coalesce(sir_staging.limpio(x.fila ->> 'permiso_div'), sir_staging.limpio(x.fila ->> 'autoriza_div'),
                          s.fpermiso_div::text, s.num_lotes::text) IS NOT NULL
            THEN nextval(pg_get_serial_sequence('service_record.subdivision', 'id')) END AS subdivision_id
FROM sir_staging.registro s
JOIN lote_actual l USING (tabla_origen)
JOIN (
    SELECT 'imxlibros01' AS tabla_origen, id_gabinete::bigint AS id_gabinete, to_jsonb(t) AS fila FROM sir_raw.imxlibros01 t
    UNION ALL SELECT 'imxhipotecas',     id_gabinete::bigint, to_jsonb(t) FROM sir_raw.imxhipotecas t
    UNION ALL SELECT 'imxarrendamiento', id_gabinete::bigint, to_jsonb(t) FROM sir_raw.imxarrendamiento t
    UNION ALL SELECT 'imxac',            id_gabinete::bigint, to_jsonb(t) FROM sir_raw.imxac t
    UNION ALL SELECT 'imxresoluciones',  id_gabinete::bigint, to_jsonb(t) FROM sir_raw.imxresoluciones t
    UNION ALL SELECT 'imxplanestatal',   id_gabinete::bigint, to_jsonb(t) FROM sir_raw.imxplanestatal t
    UNION ALL SELECT 'imxoperacion',     id_gabinete::bigint, to_jsonb(t) FROM sir_raw.imxoperacion t
) x USING (tabla_origen, id_gabinete)
WHERE NOT EXISTS (SELECT 1 FROM sir_migracion.migracion m
                  WHERE m.tabla_origen = s.tabla_origen AND m.id_gabinete = s.id_gabinete);
ANALYZE carga;

-- --------------------------------------------------------- details per section

INSERT INTO service_record.solicitante (id, tipo_solicitante_id, notario_id, tipo_notario_id)
SELECT solicitante_id, 2, notario_id, tipo_notario_id FROM carga WHERE solicitante_id IS NOT NULL;

INSERT INTO service_record.propiedad (id, caracter, volumen, fecha_contrato, detaller_instrumento, acto_contrato_id, reserva_id, nombre_sociedad_asociacion)
SELECT propiedad_id, sir_staging.limpio(fila ->> 'caracter'), sir_staging.limpio(fila ->> 'volumen'), finstrumento,
       sir_staging.limpio(fila ->> 'instrumento'), acto_id, reserva_id, sir_staging.limpio(fila ->> 'sociedad')
FROM carga WHERE propiedad_id IS NOT NULL;

INSERT INTO service_record.datos_arrendamiento (id, volumen, fecha_contrato, detaller_instrumento, acto_contrato_id, reserva_id)
SELECT arrendamiento_id, sir_staging.limpio(fila ->> 'volumen'), finstrumento, sir_staging.limpio(fila ->> 'instrumento'), acto_id, reserva_id
FROM carga WHERE arrendamiento_id IS NOT NULL;

INSERT INTO service_record.datos_sentencia (id, volumen, fecha_contrato, detaller_instrumento, act_id, reserva_id)
SELECT sentencia_id, sir_staging.limpio(fila ->> 'volumen'), finstrumento, sir_staging.limpio(fila ->> 'instrumento'), acto_id, reserva_id
FROM carga WHERE sentencia_id IS NOT NULL;

INSERT INTO service_record.datos_anotacion_marginal (id, volumen, fecha_contrato, detaller_instrumento, acto_contrato_id, reserva_id)
SELECT anotacion_id, sir_staging.limpio(fila ->> 'volumen'), finstrumento, sir_staging.limpio(fila ->> 'instrumento'), acto_id, reserva_id
FROM carga WHERE anotacion_id IS NOT NULL;

INSERT INTO service_record.multiple_operaciones (id, volumen, fecha_contrato, detaller_instrumento, acto_contrato_id, reserva_id)
SELECT multiple_id, sir_staging.limpio(fila ->> 'volumen'), finstrumento, sir_staging.limpio(fila ->> 'instrumento'), acto_id, reserva_id
FROM carga WHERE multiple_id IS NOT NULL;

INSERT INTO service_record.subdivision (id, numero_permiso, autorizado_por, fecha_contrato, numero_lotes)
SELECT subdivision_id, coalesce(sir_staging.limpio(fila ->> 'permiso_div'), ''), coalesce(sir_staging.limpio(fila ->> 'autoriza_div'), ''),
       fpermiso_div, num_lotes
FROM carga WHERE subdivision_id IS NOT NULL;

-- --------------------------------------------------------------------- record
-- No status and no validity: SIR has none (agreement of 2026-09-22).
-- oficina_id takes the column default (1, CENTRO), like the previous procedures.

INSERT INTO service_record.registro_servicio (
    id, origen_id, seccion_id, activo, vigencia, folio, tomo, registro, fecha_registro, fecha_prelacion, finscripcion,
    ventanilla_unica, reservante, clave_catastro, solicitante_id, propiedad_id, subdivision_id, datos_arrendamiento_id,
    datos_sentencia_id, detalles_anotacion_marginal_id, datos_multi_operacione_id, service_record_raw)
SELECT servicio_id, 2, seccion_id, activo, NULL, sir_staging.limpio(fila ->> 'foliotramite'), tomo, registro, now(), fprelacion, finscripcion,
       ventanilla_unica, sir_staging.limpio(fila ->> 'reservante'), sir_staging.limpio(fila ->> 'clv_catastro'),
       solicitante_id, propiedad_id, subdivision_id, arrendamiento_id, sentencia_id, anotacion_id, multiple_id, fila
FROM carga ORDER BY servicio_id;

INSERT INTO service_record.pago (registro_servicio_id, posicion, folio, monto, exento)
SELECT servicio_id, 0, folio_recibo, monto, exento FROM carga
WHERE tabla_origen = 'imxoperacion' AND (folio_recibo IS NOT NULL OR monto IS NOT NULL);

INSERT INTO service_record.interesado (registro_servicio_id, nombre, tipo_solicitante_id, tipo_interesado_id)
SELECT c.servicio_id, p.nombre, 1, p.tipo
FROM carga c
CROSS JOIN LATERAL (VALUES
    (1, sir_staging.limpio(coalesce(fila ->> 'vendedor', fila ->> 'acreedor', fila ->> 'arrendador', fila ->> 'entidad', fila ->> 'enajenantes')),
        CASE seccion_id WHEN 1 THEN 2 WHEN 2 THEN 3 WHEN 3 THEN 5 WHEN 5 THEN 7 END),
    (2, sir_staging.limpio(coalesce(fila ->> 'comprador', fila ->> 'deudor', fila ->> 'arrendatario', fila ->> 'persona', fila ->> 'adquirientes')),
        CASE seccion_id WHEN 1 THEN 1 WHEN 2 THEN 4 WHEN 3 THEN 6 WHEN 5 THEN 8 END)
) p(orden, nombre, tipo)
WHERE p.nombre IS NOT NULL
ORDER BY c.servicio_id, p.orden;

-- Text only; antecedente_registro_id is filled when all the sections are loaded.
INSERT INTO service_record.antecedentes (registro_servicio_id, seccion_id, tomo, registro)
SELECT servicio_id, antecedente_seccion_id, antecedente_tomo, antecedente_registro
FROM carga WHERE antecedente_seccion_id IS NOT NULL;

-- Children of a multi-operation: same fprelacion and no folio of their own. Rows
-- with a folio are other requests received in the same second.
INSERT INTO service_record.datos_operacion (registro_servicio_id, folio, seccion_id, acto_id, nomenclatura_antecedente, fecha_prelacion)
SELECT m.servicio_id,
       sir_staging.limpio(m.fila ->> 'foliotramite') || '-' || row_number() OVER (PARTITION BY m.servicio_id ORDER BY h.id_gabinete),
       h.seccion_id, h.acto_id,
       h.antecedente_seccion_id || ';' || h.antecedente_tomo || ';' || h.antecedente_registro,
       h.fprelacion
FROM carga m
JOIN sir_raw.imxoperacion o ON sir_staging.limpio(o.fprelacion) = sir_staging.limpio(m.fila ->> 'fprelacion')
                           AND sir_staging.limpio(o.foliotramite) IS NULL
JOIN sir_staging.registro h ON h.tabla_origen = 'imxoperacion' AND h.id_gabinete = o.id_gabinete::bigint AND h.seccion_id <> 9
WHERE m.seccion_id = 9;

-- -------------------------------------------------------------------- control

INSERT INTO sir_migracion.migracion (tabla_origen, id_gabinete, seccion_id, lote_id, registro_servicio_id)
SELECT tabla_origen, id_gabinete, seccion_id, lote_id, servicio_id FROM carga;

ANALYZE service_record.registro_servicio, service_record.interesado, service_record.pago, service_record.antecedentes,
        service_record.propiedad, service_record.solicitante, service_record.subdivision, service_record.datos_anotacion_marginal,
        service_record.multiple_operaciones, service_record.datos_operacion;
UPDATE sir_migracion.migracion m SET huella = h.huella
FROM sir_migracion.huellas(ARRAY(SELECT id FROM lote_actual)) h WHERE h.registro_id = m.registro_servicio_id;

UPDATE sir_migracion.lote l
SET estado = 'terminado', fin = clock_timestamp(),
    filas_leidas = (SELECT count(*) FROM sir_staging.registro s WHERE s.tabla_origen = l.tabla_origen),
    filas_escritas = (SELECT count(*) FROM carga c WHERE c.lote_id = l.id)
WHERE l.id IN (SELECT id FROM lote_actual);

SELECT id AS lote, tabla_origen, filas_leidas, filas_escritas, filas_leidas - filas_escritas AS ya_cargadas
FROM sir_migracion.lote WHERE id IN (SELECT id FROM lote_actual) ORDER BY id;
