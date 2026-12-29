-- Compares the documents of every loaded record with SIR. Changes nothing. Fails if there is any difference.
-- Usage: psql -X -1 -v ON_ERROR_STOP=1 -f sql/85_conciliacion_documentos.sql

\set ON_ERROR_STOP on
SAVEPOINT exige_transaccion;
SET client_min_messages = warning;
SET work_mem = '512MB';
SET max_parallel_workers_per_gather = 4;
SET datestyle = 'ISO';

-- One total per record on each side. The two sides are read separately, from the
-- pages on the SIR side, so that a mistake in the joins of the load shows up here.
CREATE TEMP TABLE en_sir ON COMMIT DROP AS
SELECT tabla_origen, id_gabinete, sum(filas) AS filas, sum(huella) AS huella FROM (
    SELECT 'imx' || lower(btrim(p.titulo_aplicacion)) AS tabla_origen, p.id_gabinete, count(*) AS filas,
           sum(hashtextextended(concat_ws('|', p.id_documento, btrim(d.nombre_documento, E' \t\n\r\f\v'), d.id_tipo_docto, p.numero_pagina,
               CASE WHEN lower(split_part(p.nom_archivo_org, '.', 1)) = lower(split_part(p.nom_archivo_vol, '.', 1)) THEN p.nom_archivo_org ELSE p.nom_archivo_vol END,
               btrim(v.ruta_base), regexp_replace(btrim(v.ruta_directorio), '\\+', '\\', 'g'), coalesce(d.fh_creacion, '-'), coalesce(d.fh_modificacion, '-')), 0)) AS huella
    FROM sir_raw.imx_pagina p
    JOIN sir_raw.imx_volumen v USING (volumen)
    JOIN sir_raw.imx_documento d ON btrim(d.titulo_aplicacion) = btrim(p.titulo_aplicacion)
         AND (d.id_gabinete, d.id_carpeta_padre, d.id_documento) = (p.id_gabinete, p.id_carpeta_padre, p.id_documento)
    GROUP BY 1, 2
    UNION ALL
    SELECT 'imx' || lower(btrim(d.titulo_aplicacion)), d.id_gabinete, count(*),
           sum(hashtextextended(concat_ws('|', d.id_documento, btrim(d.nombre_documento, E' \t\n\r\f\v'), d.id_tipo_docto, '', coalesce(d.fh_creacion, '-'), coalesce(d.fh_modificacion, '-')), 0))
    FROM sir_raw.imx_documento d
    WHERE NOT EXISTS (SELECT 1 FROM sir_raw.imx_pagina p WHERE btrim(p.titulo_aplicacion) = btrim(d.titulo_aplicacion)
                      AND p.id_gabinete = d.id_gabinete AND p.id_carpeta_padre = d.id_carpeta_padre AND p.id_documento = d.id_documento)
    GROUP BY 1, 2
) x GROUP BY 1, 2;

CREATE TEMP TABLE en_ifreo ON COMMIT DROP AS
SELECT servicio_id, count(*) AS filas,
       sum(hashtextextended(concat_ws('|', id_documento, nombre_documento, id_tipo_documento, coalesce(numero_pagina::text, ''),
           nombre_archivo, ruta_base, ruta_directorio, coalesce(fecha_creacion::text, '-'), coalesce(fecha_modificacion::text, '-')), 0)) AS huella
FROM service_record.tramite_documentos GROUP BY 1;

CREATE TEMP TABLE diferencia ON COMMIT DROP AS
SELECT m.tabla_origen, count(*) AS registros, count(*) FILTER (WHERE coalesce(s.filas, 0) = 0) AS sin_documentos,
       coalesce(sum(s.filas), 0) AS filas_sir, coalesce(sum(i.filas), 0) AS filas_ifreo,
       count(*) FILTER (WHERE (s.filas, s.huella) IS DISTINCT FROM (i.filas, i.huella)) AS registros_distintos
FROM sir_migracion.migracion m
LEFT JOIN en_sir s ON s.tabla_origen = m.tabla_origen AND s.id_gabinete = m.id_gabinete::text
LEFT JOIN en_ifreo i ON i.servicio_id = m.registro_servicio_id
GROUP BY 1;
SELECT * FROM diferencia ORDER BY registros DESC;

\echo In SIR but without a loaded record (certificates, commerce, and rows without a match)
SELECT s.tabla_origen, count(*) AS gabinetes, sum(s.filas) AS filas FROM en_sir s
WHERE NOT EXISTS (SELECT 1 FROM sir_migracion.migracion m WHERE m.tabla_origen = s.tabla_origen AND m.id_gabinete::text = s.id_gabinete) GROUP BY 1 ORDER BY 3 DESC;

DO $$
DECLARE
    n bigint;
BEGIN
    SELECT sum(registros_distintos) INTO n FROM diferencia;
    IF n > 0 THEN RAISE EXCEPTION 'the documents of % records differ between SIR and IFREO', n; END IF;
END $$;
