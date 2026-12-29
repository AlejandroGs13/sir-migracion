-- Deletes the documents loaded by 40_documentos.sql. Run it before 90_revertir_carga.sql.
-- If any of them changed, or a record has a cleaned version of a document, nothing is deleted.
-- Usage: psql -X -1 -v ON_ERROR_STOP=1 -f sql/91_revertir_documentos.sql

\set ON_ERROR_STOP on
SAVEPOINT exige_transaccion;  -- fails here, before any change, when -1 is missing
SET client_min_messages = warning;

SELECT pg_advisory_xact_lock(hashtext('sir_migracion.carga'));
LOCK TABLE service_record.tramite_documentos, service_record.acervo_versiones IN EXCLUSIVE MODE;

DO $$
DECLARE
    n bigint;
    total bigint;
BEGIN
    SELECT count(*) INTO n FROM sir_migracion.lote_documentos l CROSS JOIN LATERAL sir_migracion.huella_documentos(l.primer_id, l.ultimo_id) h
    WHERE (h.filas, h.huella) IS DISTINCT FROM (l.filas, l.huella);
    IF n > 0 THEN RAISE EXCEPTION 'documents changed after the load in % batches; nothing was deleted', n; END IF;

    SELECT count(*) INTO n FROM service_record.acervo_versiones v JOIN sir_migracion.migracion m ON m.registro_servicio_id = v.servicio_id;
    IF n > 0 THEN RAISE EXCEPTION '% cleaned versions belong to loaded records; nothing was deleted', n; END IF;

    SELECT count(*) INTO total FROM service_record.tramite_documentos;
    IF total = (SELECT sum(filas) FROM sir_migracion.lote_documentos) THEN
        TRUNCATE service_record.tramite_documentos;  -- only loaded rows: much faster than deleting them
    ELSE
        DELETE FROM service_record.tramite_documentos t USING sir_migracion.lote_documentos l WHERE t.id BETWEEN l.primer_id AND l.ultimo_id;
    END IF;
END $$;

SELECT coalesce(sum(filas), 0) AS filas_revertidas FROM sir_migracion.lote_documentos;
UPDATE sir_migracion.lote SET estado = 'revertido' WHERE id IN (SELECT lote_id FROM sir_migracion.lote_documentos);
DELETE FROM sir_migracion.lote_documentos;
