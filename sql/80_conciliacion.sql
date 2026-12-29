-- Compares every loaded record with SIR. Changes nothing. Fails if there is any difference.
-- Converted values come from sir_staging, free text from the original row.
-- After the application starts editing loaded records, differences are expected.
-- Usage: psql -X -1 -v ON_ERROR_STOP=1 -f sql/80_conciliacion.sql

\set ON_ERROR_STOP on
SAVEPOINT exige_transaccion;
SET client_min_messages = warning;
SET work_mem = '256MB';

\echo Records per table
SELECT s.tabla_origen, count(*) AS validados, count(r.id) AS en_ifreo, count(*) FILTER (WHERE r.activo) AS activos
FROM sir_staging.registro s
LEFT JOIN sir_migracion.migracion m USING (tabla_origen, id_gabinete)
LEFT JOIN service_record.registro_servicio r ON r.id = m.registro_servicio_id
GROUP BY 1 ORDER BY 1;

CREATE TEMP TABLE diferencia ON COMMIT DROP AS
WITH detalle AS (
    SELECT 'P' AS t, id, acto_contrato_id AS acto_id, reserva_id, fecha_contrato, volumen, detaller_instrumento, caracter, nombre_sociedad_asociacion FROM service_record.propiedad
    UNION ALL SELECT 'A', id, acto_contrato_id, reserva_id, fecha_contrato, volumen, detaller_instrumento, NULL, NULL FROM service_record.datos_arrendamiento
    UNION ALL SELECT 'S', id, act_id, reserva_id, fecha_contrato, volumen, detaller_instrumento, NULL, NULL FROM service_record.datos_sentencia
    UNION ALL SELECT 'M', id, acto_contrato_id, reserva_id, fecha_contrato, volumen, detaller_instrumento, NULL, NULL FROM service_record.datos_anotacion_marginal
    UNION ALL SELECT 'X', id, acto_contrato_id, reserva_id, fecha_contrato, volumen, detaller_instrumento, NULL, NULL FROM service_record.multiple_operaciones
), parte AS (
    SELECT registro_servicio_id, string_agg(concat_ws(':', tipo_interesado_id, nombre), '|' ORDER BY id) AS partes FROM service_record.interesado GROUP BY 1
), ante AS (
    SELECT registro_servicio_id, string_agg(concat_ws(';', seccion_id, tomo, registro), '|') AS ante, max(antecedente_registro_id) AS padre_id FROM service_record.antecedentes GROUP BY 1
), pagos AS (
    SELECT registro_servicio_id, string_agg(concat_ws('|', folio, monto::numeric, exento), '+') AS pago FROM service_record.pago GROUP BY 1
), hija AS (
    SELECT registro_servicio_id, string_agg(concat_ws('|', seccion_id, acto_id, fecha_prelacion, nomenclatura_antecedente), '+' ORDER BY id) AS hijas FROM service_record.datos_operacion GROUP BY 1
), hija_sir AS (
    SELECT s.id_gabinete, string_agg(concat_ws('|', h.seccion_id, h.acto_id, h.fprelacion, h.antecedente_seccion_id || ';' || h.antecedente_tomo || ';' || h.antecedente_registro), '+' ORDER BY h.id_gabinete) AS hijas
    FROM sir_staging.registro s
    JOIN sir_raw.imxoperacion m ON m.id_gabinete::bigint = s.id_gabinete
    JOIN sir_raw.imxoperacion o ON sir_staging.limpio(o.fprelacion) = sir_staging.limpio(m.fprelacion) AND sir_staging.limpio(o.foliotramite) IS NULL
    JOIN sir_staging.registro h ON h.tabla_origen = 'imxoperacion' AND h.id_gabinete = o.id_gabinete::bigint AND h.seccion_id <> 9
    WHERE s.tabla_origen = 'imxoperacion' AND s.seccion_id = 9
    GROUP BY 1
)
SELECT c.campo, count(*) FILTER (WHERE c.distinto) AS diferencias
FROM sir_staging.registro s
LEFT JOIN sir_migracion.migracion m USING (tabla_origen, id_gabinete)
LEFT JOIN service_record.registro_servicio r ON r.id = m.registro_servicio_id
LEFT JOIN detalle d ON (d.t, d.id) = (CASE s.seccion_id WHEN 3 THEN 'A' WHEN 5 THEN 'S' WHEN 7 THEN 'M' WHEN 9 THEN 'X' ELSE 'P' END,
        CASE s.seccion_id WHEN 3 THEN r.datos_arrendamiento_id WHEN 5 THEN r.datos_sentencia_id WHEN 7 THEN r.detalles_anotacion_marginal_id
                          WHEN 9 THEN r.datos_multi_operacione_id ELSE r.propiedad_id END)
LEFT JOIN service_record.solicitante n ON n.id = r.solicitante_id
LEFT JOIN service_record.subdivision b ON b.id = r.subdivision_id
LEFT JOIN parte ON parte.registro_servicio_id = r.id
LEFT JOIN ante  ON ante.registro_servicio_id = r.id
LEFT JOIN service_record.registro_servicio q ON q.id = ante.padre_id
LEFT JOIN pagos ON pagos.registro_servicio_id = r.id
LEFT JOIN hija  ON hija.registro_servicio_id = r.id
LEFT JOIN hija_sir ON s.tabla_origen = 'imxoperacion' AND hija_sir.id_gabinete = s.id_gabinete
CROSS JOIN LATERAL (SELECT r.service_record_raw AS f) x
CROSS JOIN LATERAL (SELECT
    sir_staging.limpio(coalesce(f ->> 'vendedor', f ->> 'acreedor', f ->> 'arrendador', f ->> 'entidad', f ->> 'enajenantes')) AS a,
    sir_staging.limpio(coalesce(f ->> 'comprador', f ->> 'deudor', f ->> 'arrendatario', f ->> 'persona', f ->> 'adquirientes')) AS b) y
CROSS JOIN LATERAL (VALUES
    ('registro existe',  r.id IS NULL),
    ('fila original',    (f ->> 'id_gabinete')::bigint IS DISTINCT FROM s.id_gabinete),
    ('origen y estado',  r.origen_id IS DISTINCT FROM 2 OR r.vigencia IS NOT NULL OR r.status_id IS NOT NULL),
    ('seccion',          r.seccion_id IS DISTINCT FROM s.seccion_id),
    ('activo',           r.activo IS DISTINCT FROM s.activo),
    ('ventanilla',       r.ventanilla_unica IS DISTINCT FROM s.ventanilla_unica),
    ('tomo y registro',  (r.tomo, r.registro) IS DISTINCT FROM (s.tomo, s.registro)),
    ('folio',            r.folio IS DISTINCT FROM sir_staging.limpio(f ->> 'foliotramite')),
    ('fecha prelacion',  r.fecha_prelacion IS DISTINCT FROM s.fprelacion),
    ('fecha inscripcion', r.finscripcion IS DISTINCT FROM s.finscripcion),
    ('reservante y clave', (r.reservante, r.clave_catastro) IS DISTINCT FROM (sir_staging.limpio(f ->> 'reservante'), sir_staging.limpio(f ->> 'clv_catastro'))),
    ('detalle existe',   d.id IS NULL),
    ('acto',             d.acto_id IS DISTINCT FROM s.acto_id),
    ('reserva',          d.reserva_id IS DISTINCT FROM s.reserva_id),
    ('fecha contrato',   d.fecha_contrato IS DISTINCT FROM s.finstrumento),
    ('volumen e instrumento', (d.volumen, d.detaller_instrumento) IS DISTINCT FROM (sir_staging.limpio(f ->> 'volumen'), sir_staging.limpio(f ->> 'instrumento'))),
    ('caracter y sociedad', (d.caracter, d.nombre_sociedad_asociacion) IS DISTINCT FROM (sir_staging.limpio(f ->> 'caracter'), sir_staging.limpio(f ->> 'sociedad'))),
    ('notario',          (n.notario_id, n.tipo_notario_id) IS DISTINCT FROM (s.notario_id, s.tipo_notario_id)),
    ('subdivision',      concat_ws('|', nullif(b.numero_permiso, ''), nullif(b.autorizado_por, ''), b.fecha_contrato, b.numero_lotes)
        IS DISTINCT FROM concat_ws('|', sir_staging.limpio(f ->> 'permiso_div'), sir_staging.limpio(f ->> 'autoriza_div'), s.fpermiso_div, s.num_lotes)),
    ('pago',             coalesce(pagos.pago, '') IS DISTINCT FROM concat_ws('|', s.folio_recibo, trim_scale(s.monto), s.exento)),
    ('interesados',      parte.partes IS DISTINCT FROM nullif(concat_ws('|',
        CASE WHEN y.a IS NOT NULL THEN concat_ws(':', (ARRAY[2,3,5,NULL,7])[s.seccion_id], y.a) END,
        CASE WHEN y.b IS NOT NULL THEN concat_ws(':', (ARRAY[1,4,6,NULL,8])[s.seccion_id], y.b) END), '')),
    ('antecedente',      ante.ante IS DISTINCT FROM s.antecedente_seccion_id || ';' || s.antecedente_tomo || ';' || s.antecedente_registro),
    ('enlace del antecedente', ante.padre_id IS NOT NULL
        AND (NOT coalesce(q.activo, false) OR q.id = r.id
             OR EXISTS (SELECT 1 FROM service_record.antecedentes v WHERE v.registro_servicio_id = q.id AND v.antecedente_registro_id = r.id)
             OR concat_ws(';', q.seccion_id, q.tomo, q.registro) IS DISTINCT FROM ante.ante)),
    ('operaciones hijas', hija.hijas IS DISTINCT FROM hija_sir.hijas)
) c(campo, distinto)
GROUP BY 1;

\echo Differences per field
SELECT * FROM diferencia ORDER BY diferencias DESC, campo;

DO $$
DECLARE
    n bigint;
BEGIN
    SELECT sum(diferencias) INTO n FROM diferencia;
    IF n > 0 THEN RAISE EXCEPTION '% differences between SIR and IFREO', n; END IF;
END $$;
