-- Compares SIR (sir_raw) with what is stored in IFREO. Read only.
-- Every number under "diferencias" must be 0.
-- Usage: psql -X -v ON_ERROR_STOP=1 -f sql/80_conciliacion.sql

SET work_mem = '256MB';

\echo Records per table
SELECT s.tabla_origen, count(*) AS validados, count(m.registro_servicio_id) AS cargados, count(r.id) AS en_ifreo,
       count(*) FILTER (WHERE r.id IS NOT NULL AND r.activo) AS activos
FROM sir_staging.registro s
LEFT JOIN sir_migracion.migracion m USING (tabla_origen, id_gabinete)
LEFT JOIN service_record.registro_servicio r ON r.id = m.registro_servicio_id
GROUP BY 1 ORDER BY 1;

\echo Differences between the original SIR row and the record
WITH d AS (
    SELECT r.*, m.tabla_origen, m.id_gabinete, r.service_record_raw AS f, m.seccion_id AS seccion_mapa,
           p.volumen, p.detaller_instrumento, p.nombre_sociedad_asociacion, g.folio AS recibo, g.monto,
           i.nombres, a.seccion_id || ';' || a.tomo || ';' || a.registro AS ante
    FROM sir_migracion.migracion m
    JOIN service_record.registro_servicio r ON r.id = m.registro_servicio_id
    LEFT JOIN (SELECT 'P' AS t, id, volumen, detaller_instrumento, nombre_sociedad_asociacion FROM service_record.propiedad
               UNION ALL SELECT 'A', id, volumen, detaller_instrumento, NULL FROM service_record.datos_arrendamiento
               UNION ALL SELECT 'S', id, volumen, detaller_instrumento, NULL FROM service_record.datos_sentencia
               UNION ALL SELECT 'M', id, volumen, detaller_instrumento, NULL FROM service_record.datos_anotacion_marginal
               UNION ALL SELECT 'X', id, volumen, detaller_instrumento, NULL FROM service_record.multiple_operaciones) p
           ON (p.t, p.id) = (CASE m.seccion_id WHEN 3 THEN 'A' WHEN 5 THEN 'S' WHEN 7 THEN 'M' WHEN 9 THEN 'X' ELSE 'P' END,
                             coalesce(r.propiedad_id, r.datos_arrendamiento_id, r.datos_sentencia_id, r.detalles_anotacion_marginal_id, r.datos_multi_operacione_id))
    LEFT JOIN service_record.pago g ON g.registro_servicio_id = r.id
    LEFT JOIN (SELECT registro_servicio_id, string_agg(nombre, '|' ORDER BY id) AS nombres FROM service_record.interesado GROUP BY 1) i ON i.registro_servicio_id = r.id
    LEFT JOIN service_record.antecedentes a ON a.registro_servicio_id = r.id
)
SELECT count(*) AS comparados,
       count(*) FILTER (WHERE (f ->> 'id_gabinete')::bigint <> id_gabinete) AS otra_fila,
       count(*) FILTER (WHERE origen_id <> 2 OR vigencia IS NOT NULL OR status_id IS NOT NULL OR seccion_id <> seccion_mapa) AS control,
       count(*) FILTER (WHERE tomo IS DISTINCT FROM sir_staging.limpio(f ->> 'tomo') OR registro IS DISTINCT FROM sir_staging.limpio(f ->> 'registro')) AS tomo_registro,
       count(*) FILTER (WHERE folio IS DISTINCT FROM sir_staging.limpio(f ->> 'foliotramite')) AS folio,
       count(*) FILTER (WHERE volumen IS DISTINCT FROM sir_staging.limpio(f ->> 'volumen')
                           OR detaller_instrumento IS DISTINCT FROM sir_staging.limpio(f ->> 'instrumento')
                           OR nombre_sociedad_asociacion IS DISTINCT FROM sir_staging.limpio(f ->> 'sociedad')) AS detalle,
       count(*) FILTER (WHERE recibo IS DISTINCT FROM sir_staging.limpio(f ->> 'folio_recibo')) AS recibo,
       count(*) FILTER (WHERE nombres IS DISTINCT FROM nullif(concat_ws('|',
              sir_staging.limpio(coalesce(f ->> 'vendedor', f ->> 'acreedor', f ->> 'arrendador', f ->> 'entidad', f ->> 'enajenantes')),
              sir_staging.limpio(coalesce(f ->> 'comprador', f ->> 'deudor', f ->> 'arrendatario', f ->> 'persona', f ->> 'adquirientes'))), '')) AS interesados,
       count(*) FILTER (WHERE ante IS NOT NULL AND regexp_replace(ante, '^0+', '') <> regexp_replace(sir_staging.limpio(f ->> 'antecedentes'), '^0+', '')) AS antecedente,
       count(*) FILTER (WHERE finscripcion IS NOT NULL AND f ->> 'finscripcion' !~ ('^\s*0?' || extract(day FROM finscripcion) || '[/-]0?' || extract(month FROM finscripcion) || '[/-]' || extract(year FROM finscripcion))) AS finscripcion
FROM d;

\echo SIR sums against IFREO sums
SELECT 'monto' AS dato, (SELECT sum(sir_staging.monto(monto_recibo)) FROM sir_raw.imxoperacion WHERE sir_staging.limpio(tipo_caso) ~ '^(100)?[1-79]$') AS sir,
       (SELECT sum(g.monto::numeric) FROM service_record.pago g JOIN sir_migracion.migracion m USING (registro_servicio_id)) AS ifreo;

\echo Multi-operations
SELECT count(*) AS multioperaciones, count(h.n) AS con_hijas, sum(h.n) AS hijas, max(h.n) AS maximo
FROM sir_migracion.migracion m
LEFT JOIN (SELECT registro_servicio_id, count(*) AS n FROM service_record.datos_operacion GROUP BY 1) h USING (registro_servicio_id)
WHERE m.seccion_id = 9;
