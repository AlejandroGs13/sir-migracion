-- Phase 4: loads the scanned documents of the loaded records (service_record.tramite_documentos),
-- one row per page. Only names and paths: the files stay in the SIR file server.
-- Can be run again: records that already have documents are skipped.
-- Usage: psql -X -1 -v ON_ERROR_STOP=1 -f sql/40_documentos.sql
--
-- Same rows as the previous procedure (mig_documentos, V101), documents without
-- pages included, except for the file name of the pages renamed in the volume.

\set ON_ERROR_STOP on
SAVEPOINT exige_transaccion;  -- fails here, before any change, when -1 is missing
SET client_min_messages = warning;
SET work_mem = '512MB';
SET max_parallel_workers_per_gather = 4;

SELECT pg_advisory_xact_lock(hashtext('sir_migracion.carga'));
LOCK TABLE service_record.tramite_documentos IN EXCLUSIVE MODE;  -- the ids of this batch have to be consecutive

CREATE TEMP TABLE lote_documentos_actual ON COMMIT DROP AS
WITH nuevo AS (INSERT INTO sir_migracion.lote (fase) VALUES ('documentos') RETURNING id) SELECT id FROM nuevo;

-- The ids are compared as text: the export cut a few very large ones ("9.5874E+10").
-- The order matters: IFREO does not keep the folder, and id_documento repeats
-- between folders, so the row id is what tells two documents apart.
CREATE TEMP TABLE fila ON COMMIT DROP AS
SELECT m.registro_servicio_id AS servicio_id, d.id_documento::int AS id_documento, btrim(d.nombre_documento, E' \t\n\r\f\v') AS nombre_documento,
       d.id_tipo_docto::int AS id_tipo_documento, p.numero_pagina::int AS numero_pagina,
       -- The application asks for "x.tif" when the name is "x.jpg", which is the name in
       -- the volume. That does not work when the volume has another name.
       CASE WHEN lower(regexp_replace(p.nom_archivo_org, '\.[^.]*$', '')) = lower(regexp_replace(p.nom_archivo_vol, '\.[^.]*$', ''))
            THEN p.nom_archivo_org ELSE p.nom_archivo_vol END AS nombre_archivo,
       btrim(v.ruta_base, E' \t\n\r\f\v') AS ruta_base, replace(btrim(v.ruta_directorio, E' \t\n\r\f\v'), '\\', '\') AS ruta_directorio,
       d.fh_creacion::timestamp(0) AS fecha_creacion, d.fh_modificacion::timestamp(0) AS fecha_modificacion
FROM sir_migracion.migracion m
JOIN sir_raw.imx_documento d ON 'imx' || lower(btrim(d.titulo_aplicacion, E' \t\n\r\f\v')) = m.tabla_origen AND d.id_gabinete = m.id_gabinete::text
LEFT JOIN sir_raw.imx_pagina p ON btrim(p.titulo_aplicacion, E' \t\n\r\f\v') = btrim(d.titulo_aplicacion, E' \t\n\r\f\v')
     AND p.id_gabinete = d.id_gabinete AND p.id_carpeta_padre = d.id_carpeta_padre AND p.id_documento = d.id_documento
LEFT JOIN sir_raw.imx_volumen v ON v.volumen = p.volumen
WHERE NOT EXISTS (SELECT 1 FROM service_record.tramite_documentos t WHERE t.servicio_id = m.registro_servicio_id)
ORDER BY m.registro_servicio_id, d.id_carpeta_padre::int, d.id_documento::int, p.numero_pagina::int;

SELECT coalesce(max(id), 0) AS id_anterior FROM service_record.tramite_documentos \gset
INSERT INTO service_record.tramite_documentos (servicio_id, id_documento, nombre_documento, id_tipo_documento, numero_pagina,
    nombre_archivo, ruta_base, ruta_directorio, fecha_creacion, fecha_modificacion)
SELECT * FROM fila;  -- a temporary table is read in the order it was written
ANALYZE service_record.tramite_documentos;

INSERT INTO sir_migracion.lote_documentos (lote_id, primer_id, ultimo_id, filas, huella)
SELECT l.id, r.primero, r.ultimo, h.filas, h.huella
FROM lote_documentos_actual l
CROSS JOIN (SELECT max(id) - (SELECT count(*) FROM fila)::int + 1 AS primero, max(id) AS ultimo FROM service_record.tramite_documentos) r
CROSS JOIN LATERAL sir_migracion.huella_documentos(r.primero, r.ultimo) h
WHERE EXISTS (SELECT 1 FROM fila);
SELECT 1 / (filas = (SELECT count(*) FROM fila) AND primer_id > :id_anterior)::int AS ids_consecutivos  -- division by zero: the range has rows of others, or gaps
FROM sir_migracion.lote_documentos WHERE lote_id = (SELECT id FROM lote_documentos_actual);

UPDATE sir_migracion.lote SET estado = 'terminado', fin = clock_timestamp(),
    filas_leidas = (SELECT count(*) FROM fila), filas_escritas = (SELECT count(*) FROM fila)
WHERE id = (SELECT id FROM lote_documentos_actual);

SELECT count(*) AS filas, count(numero_pagina) AS paginas, count(*) FILTER (WHERE numero_pagina IS NULL) AS documentos_sin_paginas,
       count(DISTINCT servicio_id) AS registros FROM fila;
